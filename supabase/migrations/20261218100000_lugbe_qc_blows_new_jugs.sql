-- ============================================================================
-- Lugbe: QC blows jug preforms, stocks the new jugs and issues them to the Store
-- ----------------------------------------------------------------------------
-- User (2026-12-18): "enable lugbe qc to process preforms, stock new jugs and
-- issue them to store just like the way bottles are processed".
--
--   Store  issues JUG PREFORM to QC (as for bottle preforms); QC accepts.
--   QC     records the blowing and picks the new jug instead of a bottle size
--          (set_shift_jug). On submit the good jugs go straight into QC's
--          new-jug stock; the damage stays on the record only.
--   QC     may also stock new jugs not blown here (qc_stock_new_jugs).
--   QC     issues from that stock to the Store (qc_issue_new_jugs_to_store);
--          the Store accepts as before (20261217100000).
--
-- QC's new-jug stock = blown good jugs + stocked by hand - issued (waiting or
-- accepted). A sent-back or cancelled issue therefore returns to it. Issues
-- recorded before today were typed in without stock and are not taken off it.
-- Lugbe only (Kubwa unchanged). Audit-logged. Safe to run again.
-- ============================================================================

ALTER TABLE public.preform_shift_records
  ADD COLUMN IF NOT EXISTS output_material_id uuid REFERENCES public.raw_materials(id);
ALTER TABLE public.qc_jug_store_issues
  ADD COLUMN IF NOT EXISTS from_stock boolean NOT NULL DEFAULT false;

CREATE TABLE IF NOT EXISTS public.qc_new_jug_stock_ins (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  factory_id uuid NOT NULL REFERENCES public.factories(id) ON DELETE CASCADE,
  material_id uuid NOT NULL REFERENCES public.raw_materials(id) ON DELETE CASCADE,
  quantity numeric NOT NULL CHECK (quantity > 0 AND quantity = trunc(quantity)),
  note text,
  client_ref uuid UNIQUE,
  created_by uuid REFERENCES auth.users(id),
  created_at timestamptz NOT NULL DEFAULT now()
);
ALTER TABLE public.qc_new_jug_stock_ins ENABLE ROW LEVEL SECURITY;
GRANT SELECT ON public.qc_new_jug_stock_ins TO authenticated;
GRANT ALL ON public.qc_new_jug_stock_ins TO service_role;
DROP POLICY IF EXISTS "qc new jug stock ins read" ON public.qc_new_jug_stock_ins;
CREATE POLICY "qc new jug stock ins read" ON public.qc_new_jug_stock_ins FOR SELECT TO authenticated
  USING (public.has_permission(auth.uid(), 'goods-receiving'::module_key, 'view'::action_key)
         AND public._works_in_factory(auth.uid(), factory_id));
DO $$
BEGIN
  IF EXISTS (SELECT 1 FROM pg_publication WHERE pubname = 'supabase_realtime')
     AND NOT EXISTS (SELECT 1 FROM pg_publication_tables WHERE pubname = 'supabase_realtime' AND tablename = 'qc_new_jug_stock_ins') THEN
    ALTER PUBLICATION supabase_realtime ADD TABLE public.qc_new_jug_stock_ins;
  END IF;
END $$;

-- A new jug: a jug material that is not the old (returned) one.
CREATE OR REPLACE FUNCTION public._is_new_jug_material(p_material uuid)
RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public AS $$
  SELECT public._is_jug_material(p_material)
     AND EXISTS (SELECT 1 FROM raw_materials WHERE id = p_material AND name !~* '\mold\M');
$$;
REVOKE ALL ON FUNCTION public._is_new_jug_material(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public._is_new_jug_material(uuid) TO authenticated;

CREATE OR REPLACE FUNCTION public._qc_new_jug_balance(p_material uuid)
RETURNS numeric LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public AS $$
  SELECT COALESCE((SELECT SUM(good_bottles) FROM preform_shift_records
                    WHERE output_material_id = p_material AND status = 'completed' AND NOT test_cleared), 0)
       + COALESCE((SELECT SUM(quantity) FROM qc_new_jug_stock_ins WHERE material_id = p_material), 0)
       - COALESCE((SELECT SUM(quantity) FROM qc_jug_store_issues
                    WHERE material_id = p_material AND from_stock AND status IN ('pending', 'accepted')), 0);
$$;
REVOKE ALL ON FUNCTION public._qc_new_jug_balance(uuid) FROM PUBLIC, anon, authenticated;

-- QC's new-jug stock, one row per new jug (also the pick list for blowing,
-- stocking and issuing).
CREATE OR REPLACE FUNCTION public.qc_new_jug_stock(p_factory uuid)
RETURNS TABLE(id uuid, name text, unit text, blown numeric, stocked numeric, issued numeric, balance numeric)
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public AS $$
#variable_conflict use_column
BEGIN
  IF NOT (public.has_permission(auth.uid(), 'goods-receiving'::module_key, 'view'::action_key)
          OR public.has_permission(auth.uid(), 'preform-production'::module_key, 'view'::action_key))
     OR NOT public._works_in_factory(auth.uid(), p_factory) THEN
    RAISE EXCEPTION 'Insufficient permissions';
  END IF;
  RETURN QUERY
  SELECT m.id, m.name::text, m.unit::text,
         COALESCE((SELECT SUM(r.good_bottles) FROM preform_shift_records r
                    WHERE r.output_material_id = m.id AND r.status = 'completed' AND NOT r.test_cleared), 0),
         COALESCE((SELECT SUM(s.quantity) FROM qc_new_jug_stock_ins s WHERE s.material_id = m.id), 0),
         COALESCE((SELECT SUM(i.quantity) FROM qc_jug_store_issues i
                    WHERE i.material_id = m.id AND i.from_stock AND i.status IN ('pending', 'accepted')), 0),
         public._qc_new_jug_balance(m.id)
    FROM raw_materials m
   WHERE m.factory_id = p_factory AND public._is_new_jug_material(m.id)
   ORDER BY m.name;
END;
$$;
REVOKE ALL ON FUNCTION public.qc_new_jug_stock(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.qc_new_jug_stock(uuid) TO authenticated;

CREATE OR REPLACE FUNCTION public.qc_stock_new_jugs(payload jsonb)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE
  v_uid uuid := auth.uid();
  v_factory uuid := NULLIF(payload->>'factory_id', '')::uuid;
  v_material uuid := NULLIF(payload->>'material_id', '')::uuid;
  v_qty numeric := NULLIF(payload->>'quantity', '')::numeric;
  v_note text := NULLIF(btrim(COALESCE(payload->>'note', '')), '');
  v_client uuid := NULLIF(payload->>'client_ref', '')::uuid;
  v_id uuid;
BEGIN
  IF NOT public.has_permission(v_uid, 'goods-receiving'::module_key, 'submit'::action_key) THEN
    RAISE EXCEPTION 'Only Quality Control stocks new jugs';
  END IF;
  IF v_client IS NOT NULL THEN
    SELECT id INTO v_id FROM qc_new_jug_stock_ins WHERE client_ref = v_client;
    IF FOUND THEN RETURN jsonb_build_object('id', v_id, 'duplicate', true); END IF;
  END IF;
  IF v_factory IS NULL OR NOT public._works_in_factory(v_uid, v_factory) THEN RAISE EXCEPTION 'Insufficient permissions'; END IF;
  IF NOT EXISTS (SELECT 1 FROM factories WHERE id = v_factory AND code = 'lugbe') THEN
    RAISE EXCEPTION 'QC stocks new jugs in Lugbe only';
  END IF;
  IF NOT EXISTS (SELECT 1 FROM raw_materials WHERE id = v_material AND factory_id = v_factory)
     OR NOT public._is_new_jug_material(v_material) THEN
    RAISE EXCEPTION 'Pick the new jug';
  END IF;
  IF v_qty IS NULL OR v_qty <= 0 OR v_qty <> trunc(v_qty) THEN RAISE EXCEPTION 'Enter a whole number of jugs above 0'; END IF;

  INSERT INTO qc_new_jug_stock_ins (factory_id, material_id, quantity, note, client_ref, created_by)
  VALUES (v_factory, v_material, v_qty, v_note, v_client, v_uid)
  RETURNING id INTO v_id;
  INSERT INTO audit_logs(user_id, factory_id, action, entity, entity_id, new_value)
  VALUES (v_uid, v_factory, 'qc_stock_new_jugs', 'qc_new_jug_stock_ins', v_id::text,
          jsonb_build_object('material_id', v_material, 'quantity', v_qty, 'note', v_note));
  RETURN jsonb_build_object('id', v_id);
END;
$$;
REVOKE ALL ON FUNCTION public.qc_stock_new_jugs(jsonb) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.qc_stock_new_jugs(jsonb) TO authenticated;

-- As 20261217100000, now only from QC's new-jug stock.
CREATE OR REPLACE FUNCTION public.qc_issue_new_jugs_to_store(payload jsonb)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE
  v_uid uuid := auth.uid();
  v_factory uuid := NULLIF(payload->>'factory_id', '')::uuid;
  v_material uuid := NULLIF(payload->>'material_id', '')::uuid;
  v_qty numeric := NULLIF(payload->>'quantity', '')::numeric;
  v_note text := NULLIF(btrim(COALESCE(payload->>'note', '')), '');
  v_client uuid := NULLIF(payload->>'client_ref', '')::uuid;
  v_existing qc_jug_store_issues%ROWTYPE;
  v_m raw_materials%ROWTYPE;
  v_held numeric;
  v_ref text;
  v_id uuid;
BEGIN
  IF NOT public.has_permission(v_uid, 'goods-receiving'::module_key, 'submit'::action_key) THEN
    RAISE EXCEPTION 'Only Quality Control issues new jugs to the Store';
  END IF;
  IF v_client IS NOT NULL THEN
    SELECT * INTO v_existing FROM qc_jug_store_issues WHERE client_ref = v_client;
    IF FOUND THEN RETURN jsonb_build_object('id', v_existing.id, 'reference', v_existing.reference, 'duplicate', true); END IF;
  END IF;
  IF v_factory IS NULL OR NOT public._works_in_factory(v_uid, v_factory) THEN RAISE EXCEPTION 'Insufficient permissions'; END IF;
  IF NOT EXISTS (SELECT 1 FROM factories WHERE id = v_factory AND code = 'lugbe') THEN
    RAISE EXCEPTION 'New jugs are issued from QC to the Store in Lugbe only';
  END IF;
  -- Locked, so two issues cannot both spend the same jugs.
  SELECT * INTO v_m FROM raw_materials WHERE id = v_material AND factory_id = v_factory FOR UPDATE;
  IF NOT FOUND OR NOT public._is_new_jug_material(v_material) THEN RAISE EXCEPTION 'Pick the jug to issue'; END IF;
  IF v_qty IS NULL OR v_qty <= 0 OR v_qty <> trunc(v_qty) THEN RAISE EXCEPTION 'Enter a whole number of jugs above 0'; END IF;
  v_held := public._qc_new_jug_balance(v_material);
  IF v_qty > v_held THEN
    RAISE EXCEPTION 'Quality Control has % % in stock -- cannot issue %', v_held, v_m.name, v_qty;
  END IF;

  v_ref := 'QJS-' || to_char(now() AT TIME ZONE 'Africa/Lagos', 'YYYYMMDD') || '-' || lpad((floor(random() * 99999))::int::text, 5, '0');
  INSERT INTO qc_jug_store_issues (factory_id, material_id, quantity, reference, note, client_ref, issued_by, from_stock)
  VALUES (v_factory, v_material, v_qty, v_ref, v_note, v_client, v_uid, true)
  RETURNING id INTO v_id;
  INSERT INTO audit_logs(user_id, factory_id, action, entity, entity_id, new_value)
  VALUES (v_uid, v_factory, 'qc_issue_new_jugs_to_store', 'qc_jug_store_issues', v_id::text,
          jsonb_build_object('material', v_m.name, 'quantity', v_qty, 'reference', v_ref, 'note', v_note));
  RETURN jsonb_build_object('id', v_id, 'reference', v_ref);
END;
$$;
REVOKE ALL ON FUNCTION public.qc_issue_new_jugs_to_store(jsonb) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.qc_issue_new_jugs_to_store(jsonb) TO authenticated;

-- A draft blowing of a jug preform makes this new jug, not a bottle.
CREATE OR REPLACE FUNCTION public.set_shift_jug(p_record uuid, p_material uuid)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE
  v_r preform_shift_records%ROWTYPE;
BEGIN
  IF NOT (public._pf_can('create') OR public._pf_can('edit')) THEN RAISE EXCEPTION 'Insufficient permissions'; END IF;
  SELECT * INTO v_r FROM preform_shift_records WHERE id = p_record FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Blowing record not found'; END IF;
  IF NOT public._works_in_factory(auth.uid(), v_r.factory_id) THEN RAISE EXCEPTION 'Insufficient permissions'; END IF;
  IF v_r.operator_id <> auth.uid() AND NOT (public._pf_can('reverse') OR public._pf_is_admin()) THEN
    RAISE EXCEPTION 'You can only set the jug on your own blowing';
  END IF;
  IF v_r.status <> 'draft' THEN RAISE EXCEPTION 'This blowing has already been submitted'; END IF;
  IF NOT EXISTS (SELECT 1 FROM factories WHERE id = v_r.factory_id AND code = 'lugbe') THEN
    RAISE EXCEPTION 'QC blows new jugs in Lugbe only';
  END IF;
  IF NOT EXISTS (SELECT 1 FROM raw_materials WHERE id = v_r.material_id AND name ~* 'jug') THEN
    RAISE EXCEPTION 'Only a jug preform is blown into jugs';
  END IF;
  IF NOT EXISTS (SELECT 1 FROM raw_materials WHERE id = p_material AND factory_id = v_r.factory_id)
     OR NOT public._is_new_jug_material(p_material) THEN
    RAISE EXCEPTION 'Pick the new jug';
  END IF;
  UPDATE preform_shift_records
     SET output_material_id = p_material, output_product_id = NULL, updated_at = now()
   WHERE id = p_record;
  RETURN jsonb_build_object('record_id', p_record, 'output_material_id', p_material);
END;
$$;
REVOKE ALL ON FUNCTION public.set_shift_jug(uuid, uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.set_shift_jug(uuid, uuid) TO authenticated;

-- submit_preform_shift as 20261022100000, plus the jug route: no bottle
-- product and no stocking -- the completed record itself is QC's new-jug stock.
DO $$
DECLARE
  v_def text := pg_get_functiondef('public.submit_preform_shift(uuid)'::regprocedure);
  v_check constant text := 'IF v_r.output_product_id IS NULL THEN';
  v_route constant text := 'IF public.has_permission(v_r.operator_id, ''preform-production''::module_key, ''confirm''::action_key) THEN';
BEGIN
  IF position('output_material_id' IN v_def) > 0 THEN RETURN; END IF;
  IF position(v_check IN v_def) = 0 OR position(v_route IN v_def) = 0 THEN
    RAISE EXCEPTION 'submit_preform_shift is not as expected -- nothing changed';
  END IF;
  v_def := replace(v_def, v_check, 'IF v_r.output_product_id IS NULL AND v_r.output_material_id IS NULL THEN');
  v_def := replace(v_def, v_route,
    'IF v_r.output_material_id IS NOT NULL THEN
    UPDATE preform_shift_records SET qc_good = v_r.good_bottles, qc_rejected = 0, status = ''completed'',
           completed_at = now(), updated_at = now()
     WHERE id = p_id;
    PERFORM public._pf_audit(v_r.factory_id, ''qc_stock_blown_jugs'', ''preform_shift_records'', p_id, NULL,
      jsonb_build_object(''good_jugs'', v_r.good_bottles, ''jug_material'', v_r.output_material_id,
                         ''damaged_preforms'', v_r.damaged_preforms, ''damaged_jugs'', v_r.damaged_bottles,
                         ''other_losses'', v_r.other_losses));
    RETURN jsonb_build_object(''id'', p_id, ''status'', ''completed'', ''stocked'', v_r.good_bottles,
                              ''available'', v_held, ''usage'', v_usage, ''expected_remaining'', v_held - v_usage);
  END IF;

  ' || v_route);
  EXECUTE v_def;
END $$;

-- A blowing whose jugs have already gone to the Store cannot be reversed.
CREATE OR REPLACE FUNCTION public._guard_jug_blowing_reversal()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
BEGIN
  IF OLD.status = 'completed' AND NEW.status <> 'completed' AND OLD.output_material_id IS NOT NULL
     AND public._qc_new_jug_balance(OLD.output_material_id) < OLD.good_bottles THEN
    RAISE EXCEPTION 'These jugs have been issued to the Store -- the blowing cannot be reversed';
  END IF;
  RETURN NEW;
END;
$$;
DROP TRIGGER IF EXISTS guard_jug_blowing_reversal ON public.preform_shift_records;
CREATE TRIGGER guard_jug_blowing_reversal BEFORE UPDATE OF status ON public.preform_shift_records
  FOR EACH ROW EXECUTE FUNCTION public._guard_jug_blowing_reversal();

NOTIFY pgrst, 'reload schema';
