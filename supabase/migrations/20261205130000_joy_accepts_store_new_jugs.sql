-- ============================================================================
-- Joy Oladayo (Kubwa QC) accepts the New Jug the Store (Ani Austin) issues
-- ----------------------------------------------------------------------------
-- User (2026-12-05), with Received from Store showing "New Jug -- Elim 700g
-- Bottle, 410 Bottle, Collected By Joy Oladayo, Issued By Ani Austin" still
-- waiting: "enable qc joy to accept new jug issued from store (austin)".
--
-- Confirming / rejecting a Store -> QC issue no longer depends only on the
-- goods-receiving right and the factory check:
--   * the person the issue is named to may always confirm or reject it;
--   * a factory's jug acceptor (qc_jug_acceptors -- Joy for Kubwa) may
--     confirm or reject any waiting jug issue of that factory;
--   * everyone else as before (goods-receiving submit + works in the factory);
--   * whoever issued the stock still can't confirm it.
-- Joy is (re)set as Kubwa's jug acceptor with Received from Store rights
-- (goods-receiving view + submit, Quality Control page). Unnamed waiting jug
-- issues in Kubwa are put in her name.
-- Shows a result table. Audit-logged. Safe to run again.
-- ============================================================================

CREATE OR REPLACE FUNCTION public._qc_may_act_on_receipt(p_uid uuid, p_r public.qc_store_receipts)
RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public AS $$
  SELECT p_uid IS NOT NULL AND (
       p_r.issued_to_user = p_uid
    OR (public._qc_jug_acceptor(p_uid, p_r.factory_id) AND public._is_jug_material(p_r.material_id))
    OR (public.has_permission(p_uid, 'goods-receiving'::module_key, 'submit'::action_key)
        AND public._works_in_factory(p_uid, p_r.factory_id)));
$$;
REVOKE ALL ON FUNCTION public._qc_may_act_on_receipt(uuid, public.qc_store_receipts) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public._qc_may_act_on_receipt(uuid, public.qc_store_receipts) TO authenticated;

-- As 20261202130000, with the check above.
CREATE OR REPLACE FUNCTION public.qc_confirm_store_receipt(p_id uuid)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE v_uid uuid := auth.uid(); v_r qc_store_receipts%ROWTYPE;
BEGIN
  SELECT * INTO v_r FROM qc_store_receipts WHERE id = p_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Issue not found'; END IF;
  IF NOT public._qc_may_act_on_receipt(v_uid, v_r) THEN
    RAISE EXCEPTION 'Insufficient permissions';
  END IF;
  IF v_r.status = 'confirmed' THEN
    RETURN jsonb_build_object('id', p_id, 'confirmed', true, 'already', true);
  END IF;
  IF v_r.status = 'rejected' THEN
    RAISE EXCEPTION 'This issue was rejected and went back to the Store';
  END IF;
  IF v_r.issued_by = v_uid THEN
    RAISE EXCEPTION 'You issued this stock -- someone in Quality Control confirms receiving it';
  END IF;
  UPDATE qc_store_receipts SET status = 'confirmed', confirmed_by = v_uid, confirmed_at = now() WHERE id = p_id;
  INSERT INTO audit_logs(user_id, factory_id, action, entity, entity_id, new_value)
  VALUES (v_uid, v_r.factory_id, 'qc_confirm_store_receipt', 'qc_store_receipts', p_id::text,
          jsonb_build_object('material_id', v_r.material_id, 'quantity', v_r.quantity));
  RETURN jsonb_build_object('id', p_id, 'confirmed', true);
END;
$$;
REVOKE ALL ON FUNCTION public.qc_confirm_store_receipt(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.qc_confirm_store_receipt(uuid) TO authenticated;

CREATE OR REPLACE FUNCTION public.qc_reject_store_receipt(p_id uuid, p_reason text)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE
  v_uid uuid := auth.uid();
  v_reason text := btrim(COALESCE(p_reason, ''));
  v_r qc_store_receipts%ROWTYPE;
  v_mv raw_material_movements%ROWTYPE;
  v_m raw_materials%ROWTYPE;
  v_cost numeric;
BEGIN
  IF length(v_reason) < 3 THEN RAISE EXCEPTION 'Give the reason for rejecting it'; END IF;
  SELECT * INTO v_r FROM qc_store_receipts WHERE id = p_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Issue not found'; END IF;
  IF NOT public._qc_may_act_on_receipt(v_uid, v_r) THEN
    RAISE EXCEPTION 'Insufficient permissions';
  END IF;
  IF v_r.status <> 'pending' THEN
    RAISE EXCEPTION 'This issue is already %', CASE v_r.status WHEN 'confirmed' THEN 'confirmed as received' ELSE v_r.status END;
  END IF;
  IF v_r.issued_by = v_uid THEN
    RAISE EXCEPTION 'You issued this stock -- someone in Quality Control decides whether to accept it';
  END IF;

  SELECT * INTO v_mv FROM raw_material_movements WHERE id = v_r.movement_id;
  SELECT * INTO v_m FROM raw_materials WHERE id = v_r.material_id FOR UPDATE;
  v_cost := COALESCE(v_mv.unit_cost, v_m.unit_cost, 0);

  UPDATE raw_materials SET
    current_stock = current_stock + v_r.quantity,
    current_value = current_value + v_r.quantity * v_cost,
    updated_at = now()
  WHERE id = v_r.material_id;
  INSERT INTO raw_material_movements(factory_id, material_id, movement_type, quantity, unit_cost, reference, reason, user_id,
                                     quantity_before, quantity_after)
  VALUES (v_r.factory_id, v_r.material_id, 'returned', v_r.quantity, v_cost, COALESCE(v_mv.reference, 'QC rejection'),
          'Rejected by Quality Control: ' || v_reason, v_uid, v_m.current_stock, v_m.current_stock + v_r.quantity);

  UPDATE qc_store_receipts SET status = 'rejected', reject_reason = v_reason, rejected_by = v_uid, rejected_at = now()
   WHERE id = p_id;
  INSERT INTO audit_logs(user_id, factory_id, action, entity, entity_id, new_value)
  VALUES (v_uid, v_r.factory_id, 'qc_reject_store_receipt', 'qc_store_receipts', p_id::text,
          jsonb_build_object('material_id', v_r.material_id, 'quantity', v_r.quantity, 'reason', v_reason,
                             'store_stock_after', v_m.current_stock + v_r.quantity));
  RETURN jsonb_build_object('id', p_id, 'rejected', true, 'store_stock', v_m.current_stock + v_r.quantity);
END;
$$;
REVOKE ALL ON FUNCTION public.qc_reject_store_receipt(uuid, text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.qc_reject_store_receipt(uuid, text) TO authenticated;

-- ---------------------------------------------------------------- Joy
CREATE TEMP TABLE IF NOT EXISTS _joy_report(n serial, what text, detail text) ON COMMIT PRESERVE ROWS;
TRUNCATE _joy_report;

DO $$
DECLARE
  v_f uuid := (SELECT id FROM factories WHERE code = 'water');
  v_n int;
  v_user uuid;
  v_name text;
  v_status text;
  v_named int;
  r record;
BEGIN
  IF v_f IS NULL THEN INSERT INTO _joy_report(what, detail) VALUES ('Skipped', 'no Kubwa factory'); RETURN; END IF;
  SELECT count(*) INTO v_n FROM profiles
   WHERE (COALESCE(full_name, '') || ' ' || COALESCE(email, '')) ~* 'joy'
     AND (COALESCE(full_name, '') || ' ' || COALESCE(email, '')) ~* 'oladayo';
  IF v_n <> 1 THEN
    INSERT INTO _joy_report(what, detail) VALUES ('Skipped Joy', v_n || ' accounts match "Joy Oladayo" -- nothing changed');
    RETURN;
  END IF;
  SELECT id, COALESCE(NULLIF(full_name, ''), email), status INTO v_user, v_name, v_status FROM profiles
   WHERE (COALESCE(full_name, '') || ' ' || COALESCE(email, '')) ~* 'joy'
     AND (COALESCE(full_name, '') || ' ' || COALESCE(email, '')) ~* 'oladayo';

  INSERT INTO qc_jug_acceptors(user_id, factory_id) VALUES (v_user, v_f) ON CONFLICT DO NOTHING;

  INSERT INTO permission_overrides (user_id, module, action, granted)
  SELECT v_user, 'goods-receiving'::module_key, a::action_key, true
    FROM unnest(ARRAY['view', 'submit']) AS a
  ON CONFLICT (user_id, module, action) DO UPDATE SET granted = true, granted_at = now();
  INSERT INTO user_page_access (user_id, page_id, granted)
  VALUES (v_user, 'Quality Control › Inspections', true)
  ON CONFLICT (user_id, page_id) DO UPDATE SET granted = true, granted_at = now();

  UPDATE qc_store_receipts SET issued_to_user = v_user
   WHERE factory_id = v_f AND status = 'pending' AND issued_to_user IS NULL
     AND public._is_jug_material(material_id);
  GET DIAGNOSTICS v_named = ROW_COUNT;

  INSERT INTO _joy_report(what, detail) VALUES
    ('Joy', v_name || ' -- account ' || COALESCE(v_status, '?')
            || CASE WHEN EXISTS (SELECT 1 FROM user_roles WHERE user_id = v_user) THEN '' ELSE ' (NO ROLE -- approve her account)' END),
    ('Kubwa jug acceptor', 'yes'),
    ('Received from Store rights', CASE WHEN public.has_permission(v_user, 'goods-receiving'::module_key, 'submit'::action_key)
                                        THEN 'confirm / reject: yes' ELSE 'confirm / reject: NO (no role)' END),
    ('Unnamed jug issues put in her name', v_named::text);

  FOR r IN SELECT q.quantity, rm.name, rm.unit, q.issued_at,
                  COALESCE((SELECT COALESCE(NULLIF(full_name, ''), email) FROM profiles WHERE id = q.issued_to_user), 'nobody') AS to_name,
                  COALESCE((SELECT COALESCE(NULLIF(full_name, ''), email) FROM profiles WHERE id = q.issued_by), '?') AS by_name
             FROM qc_store_receipts q JOIN raw_materials rm ON rm.id = q.material_id
            WHERE q.factory_id = v_f AND q.status = 'pending' AND public._is_jug_material(q.material_id)
            ORDER BY q.issued_at LOOP
    INSERT INTO _joy_report(what, detail)
    VALUES ('Waiting: ' || trim_scale(r.quantity) || ' ' || COALESCE(r.unit, '') || ' ' || r.name,
            to_char(r.issued_at AT TIME ZONE 'Africa/Lagos', 'DD-MM-YYYY HH24:MI') || ', by ' || r.by_name
            || ', named to ' || r.to_name || ' -- Joy can accept');
  END LOOP;

  INSERT INTO audit_logs(user_id, factory_id, action, entity, entity_id, new_value)
  VALUES (auth.uid(), v_f, 'qc_jug_acceptor', 'qc_jug_acceptors', v_user::text,
          jsonb_build_object('who', v_name, 'waiting_issues_named', v_named,
                             'reason', 'Joy accepts the New Jug the Store (Ani Austin) issues to QC (user, 2026-12-05)'));
END $$;

NOTIFY pgrst, 'reload schema';

SELECT n AS "#", what AS "What", detail AS "Detail" FROM _joy_report ORDER BY n;
