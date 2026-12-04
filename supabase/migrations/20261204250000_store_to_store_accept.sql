-- ============================================================================
-- Store -> other factory's Store: the receiving Store sees it and accepts it
-- ----------------------------------------------------------------------------
-- User (2026-12-04): "kubwa store should see and accept stocks issued from
-- lugbe store, stella just issued 250 new blown jugs to kubwa".
-- Until now (20261204240000) a Store -> Store issue went straight into the
-- other Store's stock. Now it waits:
--   store_transfer_receipts   one per issue: pending -> accepted | rejected
--   issue_raw_material        to_dept 'store': the sending Store's stock goes
--                             out as before; the other factory gets a pending
--                             receipt (nothing in its stock yet)
--   accept_store_transfer     a Store person of the receiving factory (not
--                             the one who issued it): stock + value in, a
--                             'transferred' line "Received from <factory>
--                             Store -- accepted by <name>"
--   reject_store_transfer     with a reason: back into the sending Store
--                             ('returned' line), nothing added here
--   store_transfers(factory)  incoming and outgoing, for the Store page
-- Store -> Store issues already made under 20261204240000 (Stella's 250 NEW
-- BLOWN JUGS) are turned into pending receipts: their 'transferred' line is
-- taken off and the stock it added comes back off, so the Kubwa Store
-- accepts them like any new one (skipped, with a notice, if that stock was
-- already used). Safe to run again.
-- ============================================================================

CREATE TABLE IF NOT EXISTS public.store_transfer_receipts (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  factory_id uuid NOT NULL REFERENCES public.factories(id) ON DELETE CASCADE,
  material_id uuid NOT NULL REFERENCES public.raw_materials(id) ON DELETE CASCADE,
  from_factory_id uuid NOT NULL REFERENCES public.factories(id) ON DELETE CASCADE,
  source_material_id uuid NOT NULL REFERENCES public.raw_materials(id) ON DELETE CASCADE,
  source_movement_id uuid,
  quantity numeric NOT NULL CHECK (quantity > 0),
  unit_cost numeric NOT NULL DEFAULT 0,
  reference text,
  note text,
  issued_to_user uuid REFERENCES auth.users(id),
  issued_by uuid REFERENCES auth.users(id),
  issued_at timestamptz NOT NULL DEFAULT now(),
  status text NOT NULL DEFAULT 'pending' CHECK (status IN ('pending', 'accepted', 'rejected')),
  responded_by uuid REFERENCES auth.users(id),
  responded_at timestamptz,
  response_note text
);
CREATE INDEX IF NOT EXISTS store_transfer_receipts_factory_idx ON public.store_transfer_receipts (factory_id, status);
CREATE INDEX IF NOT EXISTS store_transfer_receipts_from_idx ON public.store_transfer_receipts (from_factory_id);
CREATE UNIQUE INDEX IF NOT EXISTS store_transfer_receipts_source_mv ON public.store_transfer_receipts (source_movement_id)
  WHERE source_movement_id IS NOT NULL;
ALTER TABLE public.store_transfer_receipts ENABLE ROW LEVEL SECURITY;
GRANT SELECT ON public.store_transfer_receipts TO authenticated;
GRANT ALL ON public.store_transfer_receipts TO service_role;
DROP POLICY IF EXISTS "store transfer receipts read" ON public.store_transfer_receipts;
CREATE POLICY "store transfer receipts read" ON public.store_transfer_receipts FOR SELECT TO authenticated
  USING (public.has_permission(auth.uid(), 'raw-materials'::module_key, 'view'::action_key)
         AND (public._works_in_factory(auth.uid(), factory_id) OR public._works_in_factory(auth.uid(), from_factory_id)));
DO $$
BEGIN
  IF EXISTS (SELECT 1 FROM pg_publication WHERE pubname = 'supabase_realtime')
     AND NOT EXISTS (SELECT 1 FROM pg_publication_tables WHERE pubname = 'supabase_realtime' AND tablename = 'store_transfer_receipts') THEN
    ALTER PUBLICATION supabase_realtime ADD TABLE public.store_transfer_receipts;
  END IF;
END $$;

-- As 20261204240000; to_dept 'store' leaves a pending receipt.
CREATE OR REPLACE FUNCTION public.issue_raw_material(payload jsonb)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_uid uuid := auth.uid();
  v_material_id uuid := (payload->>'material_id')::uuid;
  v_qty numeric := (payload->>'quantity')::numeric;
  v_reason text := NULLIF(btrim(COALESCE(payload->>'reason', '')), '');
  v_note text;
  v_reference text := payload->>'reference';
  v_purpose text := COALESCE(payload->>'purpose', 'production');
  v_dept text := NULLIF(payload->>'issued_to_department', '');
  v_to_user uuid := NULLIF(payload->>'issued_to_user', '')::uuid;
  v_collected_by text := NULLIF(btrim(COALESCE(payload->>'collected_by', '')), '');
  v_to_code text := NULLIF(payload->>'to_factory', '');
  v_to_dept text := NULLIF(payload->>'to_dept', '');
  v_site boolean;
  v_to_label text;
  v_movement_type movement_type;
  v_material raw_materials%ROWTYPE;
  v_move_cost numeric;
  v_dest uuid;
  v_dest_name text;
  v_src_name text;
  v_dst raw_materials%ROWTYPE;
BEGIN
  IF NOT public.has_permission(v_uid, 'raw-materials'::module_key, 'write'::action_key) THEN RAISE EXCEPTION 'Insufficient permissions'; END IF;
  IF v_qty IS NULL OR v_qty <= 0 THEN RAISE EXCEPTION 'Quantity must be > 0'; END IF;

  -- Older form: lugbe_to = to Lugbe's QC / PM.
  IF NULLIF(payload->>'lugbe_to', '') IS NOT NULL AND v_to_code IS NULL THEN
    v_to_code := 'lugbe';
    v_to_dept := payload->>'lugbe_to';
  END IF;
  IF v_to_code IS NOT NULL THEN
    IF v_to_code NOT IN ('water', 'lugbe') THEN RAISE EXCEPTION 'Issue to Kubwa or Lugbe Factory'; END IF;
    IF v_to_dept IS NULL OR v_to_dept NOT IN ('quality_control', 'production', 'store') THEN
      RAISE EXCEPTION 'Pick that factory''s Quality Control, Production Manager or Store';
    END IF;
    v_dept := CASE v_to_code WHEN 'water' THEN 'kubwa' ELSE 'lugbe' END;
  END IF;

  IF v_dept IS NOT NULL AND v_dept NOT IN ('production', 'quality_control', 'lugbe', 'jos', 'kubwa') THEN
    RAISE EXCEPTION 'Issue to Production, Quality Control, Kubwa, Lugbe or Jos';
  END IF;
  IF v_dept = 'kubwa' AND v_to_code IS NULL THEN
    RAISE EXCEPTION 'Pick Kubwa''s Quality Control or Production Manager';
  END IF;
  v_site := v_dept IN ('lugbe', 'jos', 'kubwa');

  IF v_to_user IS NOT NULL THEN
    IF v_dept IS NULL THEN RAISE EXCEPTION 'Pick the department the person belongs to'; END IF;
    IF v_to_code IS NOT NULL THEN
      -- A named PM / QC / Store person of the receiving factory.
      IF NOT (CASE WHEN v_to_dept = 'store' THEN public._is_store_person(v_to_user)
                  ELSE public._issue_department_member(v_to_user, v_to_dept) END)
         OR COALESCE((SELECT active_factory_id FROM profiles WHERE id = v_to_user),
                     (SELECT id FROM factories WHERE code = 'water'))
            IS DISTINCT FROM (SELECT id FROM factories WHERE code = v_to_code) THEN
        RAISE EXCEPTION 'That person is not % of %',
          CASE v_to_dept WHEN 'production' THEN 'a Production Manager' WHEN 'store' THEN 'in the Store'
                         ELSE 'in Quality Control' END,
          (SELECT name FROM factories WHERE code = v_to_code);
      END IF;
    ELSIF v_dept = 'jos' THEN
      IF (SELECT active_factory_id FROM profiles WHERE id = v_to_user)
         IS DISTINCT FROM (SELECT id FROM factories WHERE code = 'jos') THEN
        RAISE EXCEPTION 'That person is not a Jos Factory account';
      END IF;
    ELSIF v_site THEN
      RAISE EXCEPTION 'An issue to a site names who collected it, not a user';
    ELSIF NOT public._issue_department_member(v_to_user, v_dept) THEN
      RAISE EXCEPTION 'That person is not in %', CASE v_dept WHEN 'production' THEN 'Production' ELSE 'Quality Control' END;
    END IF;
  END IF;
  -- Stock sent to another site is a general issue, not production use here.
  IF v_site THEN v_purpose := 'general'; END IF;
  v_movement_type := CASE WHEN v_purpose = 'production' THEN 'used_for_production'::movement_type ELSE 'issued'::movement_type END;

  SELECT * INTO v_material FROM raw_materials WHERE id = v_material_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Raw material not found'; END IF;
  IF NOT public._works_in_factory(v_uid, v_material.factory_id) THEN RAISE EXCEPTION 'Insufficient permissions'; END IF;
  IF v_material.current_stock < v_qty THEN
    RAISE EXCEPTION 'Insufficient stock: have %, need %', v_material.current_stock, v_qty;
  END IF;
  v_move_cost := public.avg_unit_cost(v_material.current_value, v_material.current_stock, v_material.unit_cost);
  v_src_name := (SELECT replace(name, ' Factory', '') FROM factories WHERE id = v_material.factory_id);

  IF v_to_code IS NOT NULL THEN
    v_dest := (SELECT id FROM factories WHERE code = v_to_code);
    IF v_dest IS NULL THEN RAISE EXCEPTION 'That factory is not set up'; END IF;
    IF v_material.factory_id = v_dest THEN RAISE EXCEPTION 'This material is already in that factory -- issue to its own QC / Production'; END IF;
    v_dest_name := (SELECT replace(name, ' Factory', '') FROM factories WHERE id = v_dest);
  END IF;

  v_note := v_reason;
  IF v_dept IS NOT NULL THEN
    v_to_label := 'Issued to ' || CASE v_dept WHEN 'production' THEN 'Production Manager'
                                              WHEN 'quality_control' THEN 'Quality Control'
                                              WHEN 'lugbe' THEN 'Lugbe'
                                              WHEN 'kubwa' THEN 'Kubwa'
                                              ELSE 'Jos' END
                  || CASE v_to_dept WHEN 'quality_control' THEN ' — Quality Control'
                                    WHEN 'production' THEN ' — Production Manager'
                                    WHEN 'store' THEN ' — Store'
                                    ELSE '' END
                  || COALESCE(' — ' || (SELECT COALESCE(NULLIF(full_name, ''), email) FROM profiles WHERE id = v_to_user), '')
                  || CASE WHEN v_site AND v_collected_by IS NOT NULL THEN ' — collected by ' || v_collected_by ELSE '' END;
    v_reason := CASE WHEN v_reason IS NULL THEN v_to_label ELSE v_to_label || ': ' || v_reason END;
  END IF;

  UPDATE raw_materials SET
    current_stock = current_stock - v_qty,
    current_value = current_value - v_qty * v_move_cost,
    updated_at = now()
  WHERE id = v_material_id;

  INSERT INTO raw_material_movements(factory_id, material_id, movement_type, quantity, unit_cost, reference, reason, user_id,
                                     quantity_before, quantity_after, issued_to_department, issued_to_user)
  VALUES (v_material.factory_id, v_material_id, v_movement_type, v_qty, v_move_cost, v_reference, v_reason, v_uid,
          v_material.current_stock, v_material.current_stock - v_qty, v_dept, v_to_user);

  -- Another factory: arrives in its Store and goes straight on to its QC / PM.
  IF v_dest IS NOT NULL THEN
    SELECT * INTO v_dst FROM raw_materials
     WHERE factory_id = v_dest
       AND lower(btrim(name)) = lower(btrim(v_material.name))
     ORDER BY (unit = v_material.unit) DESC, active DESC, created_at
     LIMIT 1
     FOR UPDATE;
    IF NOT FOUND THEN
      INSERT INTO raw_materials
      SELECT (jsonb_populate_record(NULL::raw_materials, to_jsonb(v_material) || jsonb_build_object(
        'id', gen_random_uuid(), 'factory_id', v_dest,
        'category_id', (SELECT c2.id FROM material_categories c1
                          JOIN material_categories c2
                            ON c2.factory_id = v_dest AND lower(c2.name) = lower(c1.name)
                         WHERE c1.id = v_material.category_id LIMIT 1),
        'brand_id', NULL, 'supplier_id', NULL, 'output_product_id', NULL,
        'current_stock', 0, 'current_value', 0, 'opening_stock', 0,
        'created_by', v_uid, 'created_at', now(), 'updated_at', now()))).*
      RETURNING * INTO v_dst;
    END IF;

    -- To that factory's Store: waits there until its Store accepts it
    -- (accept_store_transfer) or sends it back (reject_store_transfer).
    IF v_to_dept = 'store' THEN
      INSERT INTO store_transfer_receipts(factory_id, material_id, from_factory_id, source_material_id,
                                          source_movement_id, quantity, unit_cost, reference, note,
                                          issued_to_user, issued_by)
      VALUES (v_dest, v_dst.id, v_material.factory_id, v_material_id,
              (SELECT id FROM raw_material_movements WHERE material_id = v_material_id AND user_id = v_uid
                ORDER BY created_at DESC LIMIT 1),
              v_qty, v_move_cost, v_reference, v_note, v_to_user, v_uid);
      RETURN jsonb_build_object('material_id', v_material_id, 'destination_material_id', v_dst.id,
                                'waiting_for_store', true);
    END IF;

    INSERT INTO raw_material_movements(factory_id, material_id, movement_type, quantity, unit_cost, reference, reason, user_id,
                                       quantity_before, quantity_after)
    VALUES (v_dest, v_dst.id, 'transferred', v_qty, v_move_cost, v_reference,
            'Received from ' || v_src_name || ' Store'
              || CASE WHEN v_collected_by IS NOT NULL THEN ' — collected by ' || v_collected_by ELSE '' END,
            v_uid, v_dst.current_stock, v_dst.current_stock + v_qty);

    INSERT INTO raw_material_movements(factory_id, material_id, movement_type, quantity, unit_cost, reference, reason, user_id,
                                       quantity_before, quantity_after, issued_to_department, issued_to_user)
    VALUES (v_dest, v_dst.id,
            CASE v_to_dept WHEN 'production' THEN 'used_for_production'::movement_type ELSE 'issued'::movement_type END,
            v_qty, v_move_cost, v_reference,
            CASE v_to_dept WHEN 'production' THEN 'Issued to Production Manager' ELSE 'Issued to Quality Control' END
              || COALESCE(' — ' || (SELECT COALESCE(NULLIF(full_name, ''), email) FROM profiles WHERE id = v_to_user), '')
              || ' — from ' || v_src_name || ' Store' || COALESCE(': ' || v_note, ''),
            v_uid, v_dst.current_stock + v_qty, v_dst.current_stock, v_to_dept, v_to_user);

    UPDATE raw_materials SET updated_at = now() WHERE id = v_dst.id;
  END IF;

  RETURN jsonb_build_object('material_id', v_material_id, 'destination_material_id', v_dst.id,
                            'lugbe_material_id', CASE WHEN v_to_code = 'lugbe' THEN v_dst.id END);
END;
$$;
REVOKE ALL ON FUNCTION public.issue_raw_material(jsonb) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.issue_raw_material(jsonb) TO authenticated;

-- ---------------------------------------------------------------- accept / reject
CREATE OR REPLACE FUNCTION public.accept_store_transfer(p_id uuid)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE
  v_uid uuid := auth.uid();
  v_r store_transfer_receipts%ROWTYPE;
  v_m raw_materials%ROWTYPE;
  v_from text;
BEGIN
  IF NOT public.has_permission(v_uid, 'raw-materials'::module_key, 'write'::action_key) THEN
    RAISE EXCEPTION 'Only the Store accepts stock from the other factory''s Store';
  END IF;
  SELECT * INTO v_r FROM store_transfer_receipts WHERE id = p_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Issue not found'; END IF;
  IF NOT public._works_in_factory(v_uid, v_r.factory_id) THEN RAISE EXCEPTION 'Insufficient permissions'; END IF;
  IF v_r.status <> 'pending' THEN RAISE EXCEPTION 'This issue is already %', v_r.status; END IF;
  IF v_r.issued_by = v_uid THEN RAISE EXCEPTION 'You issued this stock -- the receiving Store accepts it'; END IF;

  SELECT * INTO v_m FROM raw_materials WHERE id = v_r.material_id FOR UPDATE;
  v_from := (SELECT replace(name, ' Factory', '') FROM factories WHERE id = v_r.from_factory_id);
  UPDATE raw_materials
     SET current_stock = current_stock + v_r.quantity,
         current_value = current_value + v_r.quantity * v_r.unit_cost,
         updated_at = now()
   WHERE id = v_r.material_id;
  INSERT INTO raw_material_movements(factory_id, material_id, movement_type, quantity, unit_cost, reference, reason, user_id,
                                     quantity_before, quantity_after)
  VALUES (v_r.factory_id, v_r.material_id, 'transferred', v_r.quantity, v_r.unit_cost, v_r.reference,
          'Received from ' || v_from || ' Store — accepted by '
            || COALESCE((SELECT COALESCE(NULLIF(full_name, ''), email) FROM profiles WHERE id = v_uid), 'the Store')
            || COALESCE(': ' || v_r.note, ''),
          v_uid, v_m.current_stock, v_m.current_stock + v_r.quantity);
  UPDATE store_transfer_receipts SET status = 'accepted', responded_by = v_uid, responded_at = now() WHERE id = p_id;
  INSERT INTO audit_logs(user_id, factory_id, action, entity, entity_id, new_value)
  VALUES (v_uid, v_r.factory_id, 'accept_store_transfer', 'store_transfer_receipts', p_id::text,
          jsonb_build_object('material', v_m.name, 'quantity', v_r.quantity, 'from', v_from,
                             'stock_after', v_m.current_stock + v_r.quantity));
  RETURN jsonb_build_object('id', p_id, 'accepted', true, 'stock', v_m.current_stock + v_r.quantity);
END;
$$;
REVOKE ALL ON FUNCTION public.accept_store_transfer(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.accept_store_transfer(uuid) TO authenticated;

CREATE OR REPLACE FUNCTION public.reject_store_transfer(p_id uuid, p_reason text)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE
  v_uid uuid := auth.uid();
  v_reason text := btrim(COALESCE(p_reason, ''));
  v_r store_transfer_receipts%ROWTYPE;
  v_src raw_materials%ROWTYPE;
  v_here text;
BEGIN
  IF NOT public.has_permission(v_uid, 'raw-materials'::module_key, 'write'::action_key) THEN
    RAISE EXCEPTION 'Only the Store decides on stock from the other factory''s Store';
  END IF;
  IF length(v_reason) < 3 THEN RAISE EXCEPTION 'Give the reason for sending it back'; END IF;
  SELECT * INTO v_r FROM store_transfer_receipts WHERE id = p_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Issue not found'; END IF;
  IF NOT public._works_in_factory(v_uid, v_r.factory_id) THEN RAISE EXCEPTION 'Insufficient permissions'; END IF;
  IF v_r.status <> 'pending' THEN RAISE EXCEPTION 'This issue is already %', v_r.status; END IF;
  IF v_r.issued_by = v_uid THEN RAISE EXCEPTION 'You issued this stock -- the receiving Store decides'; END IF;

  v_here := (SELECT replace(name, ' Factory', '') FROM factories WHERE id = v_r.factory_id);
  SELECT * INTO v_src FROM raw_materials WHERE id = v_r.source_material_id FOR UPDATE;
  UPDATE raw_materials
     SET current_stock = current_stock + v_r.quantity,
         current_value = current_value + v_r.quantity * v_r.unit_cost,
         updated_at = now()
   WHERE id = v_r.source_material_id;
  INSERT INTO raw_material_movements(factory_id, material_id, movement_type, quantity, unit_cost, reference, reason, user_id,
                                     quantity_before, quantity_after)
  VALUES (v_r.from_factory_id, v_r.source_material_id, 'returned', v_r.quantity, v_r.unit_cost, v_r.reference,
          'Sent back by ' || v_here || ' Store: ' || v_reason,
          v_uid, v_src.current_stock, v_src.current_stock + v_r.quantity);
  UPDATE store_transfer_receipts
     SET status = 'rejected', responded_by = v_uid, responded_at = now(), response_note = v_reason
   WHERE id = p_id;
  INSERT INTO audit_logs(user_id, factory_id, action, entity, entity_id, new_value)
  VALUES (v_uid, v_r.factory_id, 'reject_store_transfer', 'store_transfer_receipts', p_id::text,
          jsonb_build_object('material', v_src.name, 'quantity', v_r.quantity, 'reason', v_reason,
                             'back_in_sending_store', v_src.current_stock + v_r.quantity));
  RETURN jsonb_build_object('id', p_id, 'rejected', true);
END;
$$;
REVOKE ALL ON FUNCTION public.reject_store_transfer(uuid, text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.reject_store_transfer(uuid, text) TO authenticated;

-- Incoming and outgoing, newest first.
CREATE OR REPLACE FUNCTION public.store_transfers(p_factory uuid)
RETURNS TABLE(id uuid, direction text, other_factory text, material text, unit text, quantity numeric,
              reference text, note text, issued_at timestamptz, issued_by text, issued_to text,
              status text, responded_by text, responded_at timestamptz, response_note text)
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public AS $$
#variable_conflict use_column
BEGIN
  IF NOT public.has_permission(auth.uid(), 'raw-materials'::module_key, 'view'::action_key)
     OR NOT public._works_in_factory(auth.uid(), p_factory) THEN
    RAISE EXCEPTION 'Insufficient permissions';
  END IF;
  RETURN QUERY
  SELECT r.id, CASE WHEN r.factory_id = p_factory THEN 'in' ELSE 'out' END,
         replace(f.name, ' Factory', '')::text, m.name::text, m.unit::text, r.quantity, r.reference, r.note,
         r.issued_at,
         COALESCE(NULLIF(ib.full_name, ''), ib.email)::text,
         COALESCE(NULLIF(it.full_name, ''), it.email)::text,
         r.status,
         COALESCE(NULLIF(rb.full_name, ''), rb.email)::text, r.responded_at, r.response_note
    FROM store_transfer_receipts r
    JOIN raw_materials m ON m.id = CASE WHEN r.factory_id = p_factory THEN r.material_id ELSE r.source_material_id END
    JOIN factories f ON f.id = CASE WHEN r.factory_id = p_factory THEN r.from_factory_id ELSE r.factory_id END
    LEFT JOIN profiles ib ON ib.id = r.issued_by
    LEFT JOIN profiles it ON it.id = r.issued_to_user
    LEFT JOIN profiles rb ON rb.id = r.responded_by
   WHERE (r.factory_id = p_factory OR r.from_factory_id = p_factory)
     AND (r.status = 'pending' OR r.issued_at > now() - interval '60 days')
   ORDER BY (r.status = 'pending' AND r.factory_id = p_factory) DESC, r.issued_at DESC;
END;
$$;
REVOKE ALL ON FUNCTION public.store_transfers(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.store_transfers(uuid) TO authenticated;

-- ---------------------------------------------------------------- earlier Store -> Store issues
-- 20261204240000 wrote them as a 'transferred' line naming the person
-- ("Received from <factory> Store — for <name>", issued_to_user set).
DO $$
DECLARE
  t record;
  v_src raw_material_movements%ROWTYPE;
  v_stock numeric;
  v_n int := 0;
BEGIN
  FOR t IN SELECT m.* FROM raw_material_movements m
            WHERE m.movement_type = 'transferred' AND m.issued_to_user IS NOT NULL
              AND m.reason ~ '^Received from .* Store — for '
              AND m.factory_id IN (SELECT id FROM factories WHERE code IN ('water', 'lugbe'))
            ORDER BY m.created_at LOOP
    -- The sending line: the other factory, same reference / quantity, same moment.
    SELECT s.* INTO v_src FROM raw_material_movements s
     WHERE s.factory_id <> t.factory_id AND s.issued_to_department IN ('kubwa', 'lugbe')
       AND s.quantity = t.quantity AND s.reference IS NOT DISTINCT FROM t.reference
       AND abs(extract(epoch FROM s.created_at - t.created_at)) < 120
     ORDER BY abs(extract(epoch FROM s.created_at - t.created_at)) LIMIT 1;
    IF v_src.id IS NULL THEN
      RAISE NOTICE 'Skipped %: its sending line was not found', t.reason;
      CONTINUE;
    END IF;
    CONTINUE WHEN EXISTS (SELECT 1 FROM store_transfer_receipts WHERE source_movement_id = v_src.id);
    SELECT current_stock INTO v_stock FROM raw_materials WHERE id = t.material_id FOR UPDATE;
    IF v_stock < t.quantity THEN
      RAISE NOTICE 'Kept in stock: % (only % left, already used) -- nothing changed for it', t.reason, v_stock;
      CONTINUE;
    END IF;
    UPDATE raw_materials
       SET current_stock = current_stock - t.quantity,
           current_value = GREATEST(current_value - t.quantity * COALESCE(t.unit_cost, 0), 0),
           updated_at = now()
     WHERE id = t.material_id;
    DELETE FROM raw_material_movements WHERE id = t.id;
    INSERT INTO store_transfer_receipts(factory_id, material_id, from_factory_id, source_material_id, source_movement_id,
                                        quantity, unit_cost, reference, note, issued_to_user, issued_by, issued_at)
    VALUES (t.factory_id, t.material_id, v_src.factory_id, v_src.material_id, v_src.id,
            t.quantity, COALESCE(t.unit_cost, 0), t.reference, NULLIF(split_part(t.reason, ': ', 2), ''),
            t.issued_to_user, v_src.user_id, v_src.created_at);
    INSERT INTO audit_logs(user_id, factory_id, action, entity, entity_id, old_value, new_value)
    VALUES (auth.uid(), t.factory_id, 'store_transfer_to_pending', 'raw_material_movements', t.id::text,
            to_jsonb(t), jsonb_build_object('reason', 'Waits for the receiving Store to accept it (user, 2026-12-04)'));
    v_n := v_n + 1;
  END LOOP;
  RAISE NOTICE '% earlier Store -> Store issue(s) now wait for the receiving Store to accept them', v_n;
END $$;

-- What the Lugbe Store has sent to Kubwa today, for checking.
DO $$
DECLARE r record;
BEGIN
  FOR r IN SELECT m.created_at, rm.name, m.quantity, m.issued_to_department, m.reason
             FROM raw_material_movements m JOIN raw_materials rm ON rm.id = m.material_id
            WHERE m.factory_id = (SELECT id FROM factories WHERE code = 'lugbe')
              AND m.issued_to_department = 'kubwa'
              AND (m.created_at AT TIME ZONE 'Africa/Lagos')::date = (now() AT TIME ZONE 'Africa/Lagos')::date LOOP
    RAISE NOTICE 'Lugbe -> Kubwa today: % % at % -- %', r.quantity, r.name,
      to_char(r.created_at AT TIME ZONE 'Africa/Lagos', 'HH24:MI'), r.reason;
  END LOOP;
END $$;

NOTIFY pgrst, 'reload schema';
