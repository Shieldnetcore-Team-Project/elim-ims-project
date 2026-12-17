-- ============================================================================
-- Lugbe: QC records new jugs and issues them to the Store; the Store accepts
-- ----------------------------------------------------------------------------
-- User (2026-12-17): "in lugbe - qc - enable qc to input new jugs and issue it
-- to store and store to accept and when store accept, it should add to the
-- store for store to also issue to production and other factory like kubwa".
--
--   QC     qc_issue_new_jugs_to_store   one entry: which jug material, how many
--                                       (waits as 'pending'; QC may cancel it)
--   Store  accept_qc_jug_issue          stock of that jug material goes up at
--                                       once ('transferred' line "Received from
--                                       Quality Control -- accepted by ..."); the
--                                       person who issued it cannot accept it
--   Store  reject_qc_jug_issue          sent back to QC with a reason, nothing
--                                       added
-- Once accepted the jugs are ordinary Store stock, so the Store's existing
-- Issue (to Production, to the Kubwa Store with its own accept) works on them.
-- Lugbe only (Kubwa unchanged). Audit-logged. Safe to run again.
-- ============================================================================

CREATE TABLE IF NOT EXISTS public.qc_jug_store_issues (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  factory_id uuid NOT NULL REFERENCES public.factories(id) ON DELETE CASCADE,
  material_id uuid NOT NULL REFERENCES public.raw_materials(id) ON DELETE CASCADE,
  quantity numeric NOT NULL CHECK (quantity > 0 AND quantity = trunc(quantity)),
  reference text NOT NULL,
  note text,
  client_ref uuid UNIQUE,
  issued_by uuid REFERENCES auth.users(id),
  issued_at timestamptz NOT NULL DEFAULT now(),
  status text NOT NULL DEFAULT 'pending' CHECK (status IN ('pending', 'accepted', 'rejected', 'cancelled')),
  responded_by uuid REFERENCES auth.users(id),
  responded_at timestamptz,
  response_note text
);
CREATE INDEX IF NOT EXISTS qc_jug_store_issues_factory_idx ON public.qc_jug_store_issues (factory_id, status);
ALTER TABLE public.qc_jug_store_issues ENABLE ROW LEVEL SECURITY;
GRANT SELECT ON public.qc_jug_store_issues TO authenticated;
GRANT ALL ON public.qc_jug_store_issues TO service_role;
DROP POLICY IF EXISTS "qc jug store issues read" ON public.qc_jug_store_issues;
CREATE POLICY "qc jug store issues read" ON public.qc_jug_store_issues FOR SELECT TO authenticated
  USING ((public.has_permission(auth.uid(), 'goods-receiving'::module_key, 'view'::action_key)
          OR public.has_permission(auth.uid(), 'raw-materials'::module_key, 'view'::action_key))
         AND public._works_in_factory(auth.uid(), factory_id));
DO $$
BEGIN
  IF EXISTS (SELECT 1 FROM pg_publication WHERE pubname = 'supabase_realtime')
     AND NOT EXISTS (SELECT 1 FROM pg_publication_tables WHERE pubname = 'supabase_realtime' AND tablename = 'qc_jug_store_issues') THEN
    ALTER PUBLICATION supabase_realtime ADD TABLE public.qc_jug_store_issues;
  END IF;
END $$;

-- The factory's jug materials, for QC's pick list.
CREATE OR REPLACE FUNCTION public.qc_jug_store_materials(p_factory uuid)
RETURNS TABLE(id uuid, name text, unit text)
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public AS $$
BEGIN
  IF NOT (public.has_permission(auth.uid(), 'goods-receiving'::module_key, 'view'::action_key)
          OR public.has_permission(auth.uid(), 'raw-materials'::module_key, 'view'::action_key))
     OR NOT public._works_in_factory(auth.uid(), p_factory) THEN
    RAISE EXCEPTION 'Insufficient permissions';
  END IF;
  RETURN QUERY
  SELECT m.id, m.name::text, m.unit::text FROM raw_materials m
   WHERE m.factory_id = p_factory AND public._is_jug_material(m.id)
   ORDER BY m.name;
END;
$$;
REVOKE ALL ON FUNCTION public.qc_jug_store_materials(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.qc_jug_store_materials(uuid) TO authenticated;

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
  SELECT * INTO v_m FROM raw_materials WHERE id = v_material AND factory_id = v_factory;
  IF NOT FOUND OR NOT public._is_jug_material(v_material) THEN RAISE EXCEPTION 'Pick the jug to issue'; END IF;
  IF v_qty IS NULL OR v_qty <= 0 OR v_qty <> trunc(v_qty) THEN RAISE EXCEPTION 'Enter a whole number of jugs above 0'; END IF;

  v_ref := 'QJS-' || to_char(now() AT TIME ZONE 'Africa/Lagos', 'YYYYMMDD') || '-' || lpad((floor(random() * 99999))::int::text, 5, '0');
  INSERT INTO qc_jug_store_issues (factory_id, material_id, quantity, reference, note, client_ref, issued_by)
  VALUES (v_factory, v_material, v_qty, v_ref, v_note, v_client, v_uid)
  RETURNING id INTO v_id;
  INSERT INTO audit_logs(user_id, factory_id, action, entity, entity_id, new_value)
  VALUES (v_uid, v_factory, 'qc_issue_new_jugs_to_store', 'qc_jug_store_issues', v_id::text,
          jsonb_build_object('material', v_m.name, 'quantity', v_qty, 'reference', v_ref, 'note', v_note));
  RETURN jsonb_build_object('id', v_id, 'reference', v_ref);
END;
$$;
REVOKE ALL ON FUNCTION public.qc_issue_new_jugs_to_store(jsonb) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.qc_issue_new_jugs_to_store(jsonb) TO authenticated;

CREATE OR REPLACE FUNCTION public.cancel_qc_jug_issue(p_id uuid)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE
  v_uid uuid := auth.uid();
  v_r qc_jug_store_issues%ROWTYPE;
BEGIN
  IF NOT public.has_permission(v_uid, 'goods-receiving'::module_key, 'submit'::action_key) THEN
    RAISE EXCEPTION 'Insufficient permissions';
  END IF;
  SELECT * INTO v_r FROM qc_jug_store_issues WHERE id = p_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Issue not found'; END IF;
  IF NOT public._works_in_factory(v_uid, v_r.factory_id) THEN RAISE EXCEPTION 'Insufficient permissions'; END IF;
  IF v_r.status <> 'pending' THEN RAISE EXCEPTION 'This issue is already %', v_r.status; END IF;
  UPDATE qc_jug_store_issues SET status = 'cancelled', responded_by = v_uid, responded_at = now() WHERE id = p_id;
  INSERT INTO audit_logs(user_id, factory_id, action, entity, entity_id, new_value)
  VALUES (v_uid, v_r.factory_id, 'cancel_qc_jug_issue', 'qc_jug_store_issues', p_id::text,
          jsonb_build_object('reference', v_r.reference, 'quantity', v_r.quantity));
  RETURN jsonb_build_object('id', p_id, 'cancelled', true);
END;
$$;
REVOKE ALL ON FUNCTION public.cancel_qc_jug_issue(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.cancel_qc_jug_issue(uuid) TO authenticated;

CREATE OR REPLACE FUNCTION public.accept_qc_jug_issue(p_id uuid)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE
  v_uid uuid := auth.uid();
  v_r qc_jug_store_issues%ROWTYPE;
  v_m raw_materials%ROWTYPE;
BEGIN
  IF NOT public.has_permission(v_uid, 'raw-materials'::module_key, 'write'::action_key) THEN
    RAISE EXCEPTION 'Only the Store accepts the jugs Quality Control issues';
  END IF;
  SELECT * INTO v_r FROM qc_jug_store_issues WHERE id = p_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Issue not found'; END IF;
  IF NOT public._works_in_factory(v_uid, v_r.factory_id) THEN RAISE EXCEPTION 'Insufficient permissions'; END IF;
  IF v_r.status <> 'pending' THEN RAISE EXCEPTION 'This issue is already %', v_r.status; END IF;
  IF v_r.issued_by = v_uid THEN RAISE EXCEPTION 'You issued these jugs -- the Store accepts them'; END IF;

  SELECT * INTO v_m FROM raw_materials WHERE id = v_r.material_id FOR UPDATE;
  UPDATE raw_materials SET current_stock = current_stock + v_r.quantity, updated_at = now() WHERE id = v_r.material_id;
  INSERT INTO raw_material_movements(factory_id, material_id, movement_type, quantity, unit_cost, reference, reason, user_id,
                                     quantity_before, quantity_after)
  VALUES (v_r.factory_id, v_r.material_id, 'transferred', v_r.quantity, 0, v_r.reference,
          'Received from Quality Control — accepted by '
            || COALESCE((SELECT COALESCE(NULLIF(full_name, ''), email) FROM profiles WHERE id = v_uid), 'the Store')
            || COALESCE(': ' || v_r.note, ''),
          v_uid, v_m.current_stock, v_m.current_stock + v_r.quantity);
  UPDATE qc_jug_store_issues SET status = 'accepted', responded_by = v_uid, responded_at = now() WHERE id = p_id;
  INSERT INTO audit_logs(user_id, factory_id, action, entity, entity_id, new_value)
  VALUES (v_uid, v_r.factory_id, 'accept_qc_jug_issue', 'qc_jug_store_issues', p_id::text,
          jsonb_build_object('material', v_m.name, 'quantity', v_r.quantity, 'stock_after', v_m.current_stock + v_r.quantity));
  RETURN jsonb_build_object('id', p_id, 'accepted', true, 'stock', v_m.current_stock + v_r.quantity);
END;
$$;
REVOKE ALL ON FUNCTION public.accept_qc_jug_issue(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.accept_qc_jug_issue(uuid) TO authenticated;

CREATE OR REPLACE FUNCTION public.reject_qc_jug_issue(p_id uuid, p_reason text)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE
  v_uid uuid := auth.uid();
  v_reason text := btrim(COALESCE(p_reason, ''));
  v_r qc_jug_store_issues%ROWTYPE;
BEGIN
  IF NOT public.has_permission(v_uid, 'raw-materials'::module_key, 'write'::action_key) THEN
    RAISE EXCEPTION 'Only the Store decides on the jugs Quality Control issues';
  END IF;
  IF length(v_reason) < 3 THEN RAISE EXCEPTION 'Give the reason for sending it back'; END IF;
  SELECT * INTO v_r FROM qc_jug_store_issues WHERE id = p_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Issue not found'; END IF;
  IF NOT public._works_in_factory(v_uid, v_r.factory_id) THEN RAISE EXCEPTION 'Insufficient permissions'; END IF;
  IF v_r.status <> 'pending' THEN RAISE EXCEPTION 'This issue is already %', v_r.status; END IF;
  IF v_r.issued_by = v_uid THEN RAISE EXCEPTION 'You issued these jugs -- the Store decides'; END IF;
  UPDATE qc_jug_store_issues SET status = 'rejected', responded_by = v_uid, responded_at = now(), response_note = v_reason
   WHERE id = p_id;
  INSERT INTO audit_logs(user_id, factory_id, action, entity, entity_id, new_value)
  VALUES (v_uid, v_r.factory_id, 'reject_qc_jug_issue', 'qc_jug_store_issues', p_id::text,
          jsonb_build_object('reference', v_r.reference, 'quantity', v_r.quantity, 'reason', v_reason));
  RETURN jsonb_build_object('id', p_id, 'rejected', true);
END;
$$;
REVOKE ALL ON FUNCTION public.reject_qc_jug_issue(uuid, text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.reject_qc_jug_issue(uuid, text) TO authenticated;

-- Newest first, waiting ones on top; last 60 days.
CREATE OR REPLACE FUNCTION public.qc_jug_store_issues(p_factory uuid)
RETURNS TABLE(id uuid, material text, unit text, quantity numeric, reference text, note text,
              issued_at timestamptz, issued_by text, status text, responded_by text,
              responded_at timestamptz, response_note text)
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public AS $$
#variable_conflict use_column
BEGIN
  IF NOT (public.has_permission(auth.uid(), 'goods-receiving'::module_key, 'view'::action_key)
          OR public.has_permission(auth.uid(), 'raw-materials'::module_key, 'view'::action_key))
     OR NOT public._works_in_factory(auth.uid(), p_factory) THEN
    RAISE EXCEPTION 'Insufficient permissions';
  END IF;
  RETURN QUERY
  SELECT r.id, m.name::text, m.unit::text, r.quantity, r.reference, r.note, r.issued_at,
         COALESCE(NULLIF(ib.full_name, ''), ib.email)::text, r.status,
         COALESCE(NULLIF(rb.full_name, ''), rb.email)::text, r.responded_at, r.response_note
    FROM qc_jug_store_issues r
    JOIN raw_materials m ON m.id = r.material_id
    LEFT JOIN profiles ib ON ib.id = r.issued_by
    LEFT JOIN profiles rb ON rb.id = r.responded_by
   WHERE r.factory_id = p_factory AND (r.status = 'pending' OR r.issued_at > now() - interval '60 days')
   ORDER BY (r.status = 'pending') DESC, r.issued_at DESC;
END;
$$;
REVOKE ALL ON FUNCTION public.qc_jug_store_issues(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.qc_jug_store_issues(uuid) TO authenticated;

NOTIFY pgrst, 'reload schema';
