-- ============================================================================
-- Whoever the Store names on an issue can accept or reject it (Joy, Kubwa QC)
-- ----------------------------------------------------------------------------
-- User (2026-12-06): "qc is still unable to access the accept and cancel
-- button ... store issued her material but she can't see the accept button
-- ... enable her so she can accept the material" (Kubwa; Preform PFI-...
-- 00483 / 00484 and New Jug 410 Bottle, all Ani Austin -> Joy Oladayo).
--
-- Received from Store now shows Accept / Reject to the person an issue is
-- named to, whatever their other rights (app). On the server:
--   * Store -> QC issues (qc_confirm_store_receipt / qc_reject_store_receipt):
--     the named person, the factory's jug acceptor (jug materials), or anyone
--     with goods-receiving submit in that factory  (as 20261205130000 -- this
--     file repeats it, so running only this one is enough);
--   * preform issues (respond_preform_issue): the named operator may accept or
--     reject without the blowing "submit" right; others as before;
--   * whoever issued the stock still can't accept it.
-- Joy: goods-receiving and preform-production view + submit (any "denied"
-- override on them is turned into granted), Quality Control page, Kubwa jug
-- acceptor. Shows a result table. Audit-logged. Safe to run again.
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
-- ---------------------------------------------------------------- preforms
-- As 20261020130000; the named operator needs no other right.
CREATE OR REPLACE FUNCTION public.respond_preform_issue(p_id uuid, p_accept boolean, p_note text DEFAULT NULL)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE v_i preform_issues%ROWTYPE;
BEGIN
  SELECT * INTO v_i FROM preform_issues WHERE id = p_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Issue not found'; END IF;
  IF NOT (v_i.operator_id = auth.uid() OR public._pf_can('submit')) THEN
    RAISE EXCEPTION 'Insufficient permissions';
  END IF;
  IF v_i.status <> 'issued' THEN RAISE EXCEPTION 'This issue has already been %', v_i.status; END IF;
  IF v_i.operator_id <> auth.uid() AND NOT (public._pf_can('reverse') OR public._pf_is_admin()) THEN
    RAISE EXCEPTION 'Only the receiving operator can accept or reject this issue';
  END IF;
  IF v_i.issued_by = auth.uid() AND NOT public._pf_is_admin() THEN
    RAISE EXCEPTION 'You issued these preforms -- the person they were issued to accepts them';
  END IF;
  IF NOT p_accept AND NULLIF(btrim(COALESCE(p_note, '')), '') IS NULL THEN
    RAISE EXCEPTION 'Say why the issue is being rejected';
  END IF;

  IF p_accept THEN
    PERFORM public._pf_move(v_i.factory_id, v_i.operator_id, v_i.material_id, 'issue_in', v_i.pieces, v_i.issue_date,
                            v_i.reference, v_i.id, NULL, 'Accepted from store');
  ELSE
    PERFORM public._pf_store_back(v_i.material_id, v_i.pieces, v_i.unit_cost, v_i.reference, 'Rejected by operator: ' || p_note);
  END IF;
  UPDATE preform_issues SET status = CASE WHEN p_accept THEN 'accepted' ELSE 'rejected' END,
         responded_by = auth.uid(), responded_at = now(), response_note = NULLIF(btrim(COALESCE(p_note, '')), '')
   WHERE id = p_id;
  PERFORM public._pf_audit(v_i.factory_id, CASE WHEN p_accept THEN 'accept_preform_issue' ELSE 'reject_preform_issue' END,
                           'preform_issues', p_id, NULL, jsonb_build_object('note', p_note));
  RETURN jsonb_build_object('id', p_id, 'status', CASE WHEN p_accept THEN 'accepted' ELSE 'rejected' END);
END;
$$;
REVOKE ALL ON FUNCTION public.respond_preform_issue(uuid, boolean, text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.respond_preform_issue(uuid, boolean, text) TO authenticated;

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
  r record;
BEGIN
  IF v_f IS NULL THEN INSERT INTO _joy_report(what, detail) VALUES ('Skipped', 'no Kubwa factory'); RETURN; END IF;
  SELECT count(*) INTO v_n FROM profiles
   WHERE (COALESCE(full_name, '') || ' ' || COALESCE(email, '')) ~* 'joy'
     AND (COALESCE(full_name, '') || ' ' || COALESCE(email, '')) ~* 'oladayo';
  IF v_n <> 1 THEN
    INSERT INTO _joy_report(what, detail) VALUES ('Skipped Joy', v_n || ' accounts match "Joy Oladayo" -- nothing changed for her (the accept rule above still applies)');
    RETURN;
  END IF;
  SELECT id, COALESCE(NULLIF(full_name, ''), email), status INTO v_user, v_name, v_status FROM profiles
   WHERE (COALESCE(full_name, '') || ' ' || COALESCE(email, '')) ~* 'joy'
     AND (COALESCE(full_name, '') || ' ' || COALESCE(email, '')) ~* 'oladayo';

  INSERT INTO qc_jug_acceptors(user_id, factory_id) VALUES (v_user, v_f) ON CONFLICT DO NOTHING;
  INSERT INTO permission_overrides (user_id, module, action, granted)
  SELECT v_user, m::module_key, a::action_key, true
    FROM unnest(ARRAY['goods-receiving', 'preform-production']) AS m, unnest(ARRAY['view', 'submit']) AS a
  ON CONFLICT (user_id, module, action) DO UPDATE SET granted = true, granted_at = now();
  INSERT INTO user_page_access (user_id, page_id, granted)
  VALUES (v_user, 'Quality Control › Inspections', true)
  ON CONFLICT (user_id, page_id) DO UPDATE SET granted = true, granted_at = now();
  UPDATE qc_store_receipts SET issued_to_user = v_user
   WHERE factory_id = v_f AND status = 'pending' AND issued_to_user IS NULL
     AND public._is_jug_material(material_id);

  INSERT INTO _joy_report(what, detail) VALUES
    ('Joy', v_name || ' -- account ' || COALESCE(v_status, '?')
            || COALESCE(' -- roles: ' || (SELECT string_agg(role::text, ', ') FROM user_roles WHERE user_id = v_user),
                        ' -- NO ROLE: approve her account or she can do nothing')),
    ('Received from Store: confirm / reject', CASE WHEN public.has_permission(v_user, 'goods-receiving'::module_key, 'submit'::action_key) THEN 'yes' ELSE 'NO' END),
    ('Preforms: accept / reject', CASE WHEN public.has_permission(v_user, 'preform-production'::module_key, 'submit'::action_key) THEN 'yes' ELSE 'NO' END);

  FOR r IN
    SELECT q.issued_at AS at, trim_scale(q.quantity) || ' ' || COALESCE(rm.unit, '') || ' ' || rm.name AS what
      FROM qc_store_receipts q JOIN raw_materials rm ON rm.id = q.material_id
     WHERE q.status = 'pending' AND q.issued_to_user = v_user
    UNION ALL
    SELECT i.issued_at, trim_scale(i.pieces) || ' pcs ' || rm.name || ' (' || i.reference || ')'
      FROM preform_issues i JOIN raw_materials rm ON rm.id = i.material_id
     WHERE i.status = 'issued' AND i.operator_id = v_user
     ORDER BY 1 LOOP
    INSERT INTO _joy_report(what, detail)
    VALUES ('Waiting for her: ' || r.what, to_char(r.at AT TIME ZONE 'Africa/Lagos', 'DD-MM-YYYY HH24:MI') || ' -- she can accept / reject');
  END LOOP;

  INSERT INTO audit_logs(user_id, factory_id, action, entity, entity_id, new_value)
  VALUES (auth.uid(), v_f, 'qc_named_person_accepts', 'profiles', v_user::text,
          jsonb_build_object('who', v_name,
                             'reason', 'Joy accepts what the Store issues to her (user, 2026-12-06)'));
END $$;

NOTIFY pgrst, 'reload schema';

SELECT n AS "#", what AS "What", detail AS "Detail" FROM _joy_report ORDER BY n;
