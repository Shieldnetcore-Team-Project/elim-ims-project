-- ============================================================================
-- QC: the person a Store issue names may confirm / reject it from any factory
-- ----------------------------------------------------------------------------
-- User (2026-12-02): "since stella selected under qc liman, liman should be
-- able to see all stocks issued by her on his page to accept". Received from
-- Store now lists everything issued to the signed-in person by name, even
-- from the other factory's Store; the confirm / reject functions refused
-- those when that factory isn't the person's own. Now the named recipient
-- (issued_to_user) may always confirm or reject their own issue; everything
-- else is unchanged. Safe to run again.
-- ============================================================================

CREATE OR REPLACE FUNCTION public.qc_confirm_store_receipt(p_id uuid)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE v_uid uuid := auth.uid(); v_r qc_store_receipts%ROWTYPE;
BEGIN
  IF NOT public.has_permission(v_uid, 'goods-receiving'::module_key, 'submit'::action_key) THEN
    RAISE EXCEPTION 'Insufficient permissions';
  END IF;
  SELECT * INTO v_r FROM qc_store_receipts WHERE id = p_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Issue not found'; END IF;
  IF NOT (public._works_in_factory(v_uid, v_r.factory_id) OR v_r.issued_to_user IS NOT DISTINCT FROM v_uid AND v_uid IS NOT NULL) THEN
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
  IF NOT public.has_permission(v_uid, 'goods-receiving'::module_key, 'submit'::action_key) THEN
    RAISE EXCEPTION 'Insufficient permissions';
  END IF;
  IF length(v_reason) < 3 THEN RAISE EXCEPTION 'Give the reason for rejecting it'; END IF;
  SELECT * INTO v_r FROM qc_store_receipts WHERE id = p_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Issue not found'; END IF;
  IF NOT (public._works_in_factory(v_uid, v_r.factory_id) OR v_r.issued_to_user IS NOT DISTINCT FROM v_uid AND v_uid IS NOT NULL) THEN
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

  -- Back into the Store at the cost it left with.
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

NOTIFY pgrst, 'reload schema';
