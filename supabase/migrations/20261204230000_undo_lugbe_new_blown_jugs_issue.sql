-- ============================================================================
-- Undo Lugbe Store's issue of 250 NEW BLOWN JUGS to Kubwa Quality Control
-- ----------------------------------------------------------------------------
-- User (2026-12-04), on Joy Oladayo's Received from Store (Kubwa): "please
-- return this stock to lugbe store and take the transaction off the system"
-- -- the line issued 01-12-2026 19:12, NEW BLOWN JUGS, 250 Bottle, Collected
-- By Quality Control (department), Issued By STELLA DAUDA, "Issued to Quality
-- Control -- from Lugbe Store", not yet confirmed.
--
-- issue_raw_material (20261201150000) wrote three lines with one reference:
--   Lugbe:  'issued' to 'kubwa'     (Lugbe Store stock -250)
--   Kubwa:  'transferred' in        (arrived)
--   Kubwa:  'issued' to QC          (the Received from Store line, pending)
-- All three are deleted (the QC line goes with its movement), Lugbe Store's
-- NEW BLOWN JUGS stock and value go back up by what left, and Kubwa's NEW
-- BLOWN JUGS material is removed if this issue created it and nothing else
-- uses it. Refused -- nothing changed -- unless exactly one such issue is
-- found and Kubwa QC has not confirmed or rejected it. Audit-logged with what
-- was removed. Safe to run again (finds nothing left).
-- ============================================================================

DO $$
DECLARE
  v_l uuid := (SELECT id FROM factories WHERE code = 'lugbe');
  v_k uuid := (SELECT id FROM factories WHERE code = 'water');
  v_n int;
  v_out raw_material_movements%ROWTYPE;
  v_kubwa jsonb;
  v_receipt qc_store_receipts%ROWTYPE;
  v_kmat uuid;
  v_stock_after numeric;
  v_mat_removed boolean := false;
BEGIN
  IF v_l IS NULL OR v_k IS NULL THEN RAISE NOTICE 'Skipped: Lugbe or Kubwa factory missing'; RETURN; END IF;

  SELECT count(*) INTO v_n
    FROM raw_material_movements m JOIN raw_materials rm ON rm.id = m.material_id
   WHERE m.factory_id = v_l AND m.issued_to_department = 'kubwa'
     AND rm.name ~* 'new\s*blown\s*jug' AND m.quantity = 250
     AND (m.created_at AT TIME ZONE 'Africa/Lagos')::date = DATE '2026-12-01';
  IF v_n = 0 THEN
    RAISE NOTICE 'Nothing to undo: no Lugbe issue of 250 NEW BLOWN JUGS to Kubwa on 1 Dec -- already done';
    RETURN;
  ELSIF v_n > 1 THEN
    RAISE NOTICE 'Skipped: % such issues found -- nothing changed', v_n;
    RETURN;
  END IF;

  SELECT m.* INTO v_out
    FROM raw_material_movements m JOIN raw_materials rm ON rm.id = m.material_id
   WHERE m.factory_id = v_l AND m.issued_to_department = 'kubwa'
     AND rm.name ~* 'new\s*blown\s*jug' AND m.quantity = 250
     AND (m.created_at AT TIME ZONE 'Africa/Lagos')::date = DATE '2026-12-01'
   FOR UPDATE;

  -- Kubwa's side: same reference, same quantity.
  SELECT r.* INTO v_receipt
    FROM qc_store_receipts r JOIN raw_material_movements m ON m.id = r.movement_id
   WHERE m.factory_id = v_k AND m.reference IS NOT DISTINCT FROM v_out.reference AND m.quantity = 250
     AND abs(extract(epoch FROM m.created_at - v_out.created_at)) < 120;
  IF v_receipt.id IS NOT NULL AND v_receipt.status <> 'pending' THEN
    RAISE NOTICE 'Skipped: Kubwa QC has already % it -- nothing changed', v_receipt.status;
    RETURN;
  END IF;

  SELECT COALESCE(jsonb_agg(to_jsonb(m)), '[]'::jsonb), min(m.material_id::text)::uuid INTO v_kubwa, v_kmat
    FROM raw_material_movements m
   WHERE m.factory_id = v_k AND m.reference IS NOT DISTINCT FROM v_out.reference AND m.quantity = 250
     AND abs(extract(epoch FROM m.created_at - v_out.created_at)) < 120
     AND m.movement_type IN ('transferred', 'issued');

  -- Kubwa: the arrival and the QC line (the Received from Store row cascades).
  DELETE FROM raw_material_movements
   WHERE factory_id = v_k AND reference IS NOT DISTINCT FROM v_out.reference AND quantity = 250
     AND abs(extract(epoch FROM created_at - v_out.created_at)) < 120
     AND movement_type IN ('transferred', 'issued');

  -- Kubwa's material, if this issue created it and nothing else uses it.
  IF v_kmat IS NOT NULL
     AND NOT EXISTS (SELECT 1 FROM raw_material_movements WHERE material_id = v_kmat)
     AND (SELECT COALESCE(current_stock, 0) = 0 AND COALESCE(opening_stock, 0) = 0 FROM raw_materials WHERE id = v_kmat) THEN
    BEGIN
      DELETE FROM raw_materials WHERE id = v_kmat;
      v_mat_removed := true;
    EXCEPTION WHEN foreign_key_violation THEN
      v_mat_removed := false;  -- used elsewhere: keep it (at 0)
    END;
  END IF;

  -- Lugbe: stock back, the issue off.
  UPDATE raw_materials
     SET current_stock = current_stock + v_out.quantity,
         current_value = current_value + v_out.quantity * COALESCE(v_out.unit_cost, 0),
         updated_at = now()
   WHERE id = v_out.material_id
  RETURNING current_stock INTO v_stock_after;
  DELETE FROM raw_material_movements WHERE id = v_out.id;

  INSERT INTO audit_logs(user_id, factory_id, action, entity, entity_id, old_value, new_value)
  VALUES (auth.uid(), v_l, 'undo_store_issue', 'raw_material_movements', v_out.id::text,
          jsonb_build_object('lugbe_issue', to_jsonb(v_out), 'kubwa_lines', v_kubwa,
                             'kubwa_qc_receipt', to_jsonb(v_receipt)),
          jsonb_build_object('returned_to_lugbe_store', v_out.quantity, 'lugbe_stock_after', v_stock_after,
                             'kubwa_material_removed', v_mat_removed,
                             'reason', 'Issue taken off: 250 NEW BLOWN JUGS back to Lugbe Store (user, 2026-12-04)'));
  RAISE NOTICE '250 NEW BLOWN JUGS back in Lugbe Store (now %), issue % taken off; Kubwa lines removed: %',
    trim_scale(v_stock_after), COALESCE(v_out.reference, '(no reference)'), jsonb_array_length(v_kubwa);
END $$;
