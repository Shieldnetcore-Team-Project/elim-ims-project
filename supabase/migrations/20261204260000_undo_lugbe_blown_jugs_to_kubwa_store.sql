-- ============================================================================
-- Undo Lugbe Store's 250 NEW BLOWN JUGS sent to Kubwa (Store), clear it off
-- ----------------------------------------------------------------------------
-- User (2026-12-04): "please let reverse the 250 send to kubwa store to lugbe
-- and clear the transaction from the system".
-- Every Lugbe Store issue of 250 NEW BLOWN JUGS to Kubwa since 1 Dec that is
-- still on record is undone, whichever way it was written:
--   * straight into Kubwa Store (20261204240000): Lugbe 'issued' + Kubwa
--     'transferred' (stock added in Kubwa);
--   * waiting for Kubwa Store to accept (20261204250000): Lugbe 'issued' +
--     a store_transfer_receipts row -- or already accepted (Kubwa
--     'transferred' "accepted by ...", stock added);
--   * to Kubwa Quality Control: Lugbe 'issued' + Kubwa 'transferred' +
--     'issued' to QC and its Received from Store line (not yet confirmed).
-- For each: every line of it is deleted in both factories (and the waiting
-- receipt / QC line), the 250 go back into Lugbe Store's NEW BLOWN JUGS at
-- the cost they left with, what was added to Kubwa Store comes back off, and
-- Kubwa's NEW BLOWN JUGS material is removed if it is left empty and unused.
-- Refused for an issue -- nothing changed for it, a notice says why -- if
-- Kubwa already used the jugs or QC already confirmed them. Audit-logged with
-- everything removed. Safe to run again (finds nothing left).
-- ============================================================================

DO $$
DECLARE
  v_l uuid := (SELECT id FROM factories WHERE code = 'lugbe');
  v_k uuid := (SELECT id FROM factories WHERE code = 'water');
  v_has_str boolean := to_regclass('public.store_transfer_receipts') IS NOT NULL;
  o raw_material_movements%ROWTYPE;
  v_kids uuid[];
  v_lines jsonb;
  v_added numeric;
  v_kmat uuid;
  v_kstock numeric;
  v_receipt jsonb;
  v_rec_id uuid;
  v_rec_status text;
  v_rec_mat uuid;
  v_rec_at timestamptz;
  v_after numeric;
  v_n int := 0;
BEGIN
  IF v_l IS NULL OR v_k IS NULL THEN RAISE NOTICE 'Skipped: Lugbe or Kubwa factory missing'; RETURN; END IF;

  FOR o IN SELECT m.* FROM raw_material_movements m JOIN raw_materials rm ON rm.id = m.material_id
            WHERE m.factory_id = v_l AND m.issued_to_department = 'kubwa'
              AND rm.name ~* 'new\s*blown\s*jug' AND m.quantity = 250
              AND m.created_at >= TIMESTAMPTZ '2026-12-01 00:00+01'
            ORDER BY m.created_at LOOP
    v_receipt := NULL; v_rec_id := NULL; v_rec_status := NULL; v_rec_mat := NULL; v_rec_at := NULL;

    -- A Store -> Store receipt for it?
    IF v_has_str THEN
      EXECUTE 'SELECT id, status, material_id, responded_at, to_jsonb(r) FROM store_transfer_receipts r
                WHERE source_movement_id = $1
                   OR (source_movement_id IS NULL AND from_factory_id = $2 AND quantity = $3
                       AND abs(extract(epoch FROM issued_at - $4)) < 120)
                LIMIT 1'
        INTO v_rec_id, v_rec_status, v_rec_mat, v_rec_at, v_receipt USING o.id, v_l, o.quantity, o.created_at;
    END IF;

    -- Kubwa's lines of it: written with the issue (same reference, same
    -- moment), or the acceptance of its receipt.
    SELECT array_agg(m.id), COALESCE(jsonb_agg(to_jsonb(m)), '[]'::jsonb),
           COALESCE(SUM(CASE WHEN m.movement_type = 'transferred' THEN m.quantity ELSE -m.quantity END), 0),
           min(m.material_id::text)::uuid
      INTO v_kids, v_lines, v_added, v_kmat
      FROM raw_material_movements m
     WHERE m.factory_id = v_k AND m.quantity = o.quantity
       AND m.movement_type IN ('transferred', 'issued')
       AND ((m.reference IS NOT DISTINCT FROM o.reference AND abs(extract(epoch FROM m.created_at - o.created_at)) < 120
             AND m.reason ~ 'Lugbe Store')
            OR (v_rec_status = 'accepted' AND m.material_id = v_rec_mat AND m.movement_type = 'transferred'
                AND m.reason ~ '^Received from Lugbe Store — accepted by'
                AND abs(extract(epoch FROM m.created_at - v_rec_at)) < 120));
    v_kmat := COALESCE(v_kmat, v_rec_mat);

    -- Not if QC already confirmed it.
    IF EXISTS (SELECT 1 FROM qc_store_receipts WHERE movement_id = ANY (COALESCE(v_kids, '{}')) AND status <> 'pending') THEN
      RAISE NOTICE 'Skipped % (%): Kubwa QC already confirmed / rejected it -- nothing changed',
        to_char(o.created_at AT TIME ZONE 'Africa/Lagos', 'DD Mon HH24:MI'), o.reason;
      CONTINUE;
    END IF;
    -- Not if Kubwa Store already used what it received.
    IF v_added > 0 THEN
      SELECT current_stock INTO v_kstock FROM raw_materials WHERE id = v_kmat FOR UPDATE;
      IF COALESCE(v_kstock, 0) < v_added THEN
        RAISE NOTICE 'Skipped % (%): Kubwa Store has only % left of the % received -- nothing changed',
          to_char(o.created_at AT TIME ZONE 'Africa/Lagos', 'DD Mon HH24:MI'), o.reason, v_kstock, v_added;
        CONTINUE;
      END IF;
      UPDATE raw_materials
         SET current_stock = current_stock - v_added,
             current_value = GREATEST(current_value - v_added * COALESCE(o.unit_cost, 0), 0),
             updated_at = now()
       WHERE id = v_kmat;
    END IF;

    -- Kubwa: its lines (a QC Received from Store line goes with its movement)
    -- and the waiting / accepted receipt.
    IF v_kids IS NOT NULL THEN
      DELETE FROM raw_material_movements WHERE id = ANY (v_kids);
    END IF;
    IF v_rec_id IS NOT NULL THEN
      EXECUTE 'DELETE FROM store_transfer_receipts WHERE id = $1' USING v_rec_id;
    END IF;
    IF v_kmat IS NOT NULL
       AND NOT EXISTS (SELECT 1 FROM raw_material_movements WHERE material_id = v_kmat)
       AND (SELECT COALESCE(current_stock, 0) = 0 AND COALESCE(opening_stock, 0) = 0 FROM raw_materials WHERE id = v_kmat) THEN
      BEGIN
        DELETE FROM raw_materials WHERE id = v_kmat;
      EXCEPTION WHEN foreign_key_violation THEN
        NULL;  -- used elsewhere: keep it at 0
      END;
    END IF;

    -- Lugbe: the jugs back, the issue off.
    UPDATE raw_materials
       SET current_stock = current_stock + o.quantity,
           current_value = current_value + o.quantity * COALESCE(o.unit_cost, 0),
           updated_at = now()
     WHERE id = o.material_id
    RETURNING current_stock INTO v_after;
    DELETE FROM raw_material_movements WHERE id = o.id;

    INSERT INTO audit_logs(user_id, factory_id, action, entity, entity_id, old_value, new_value)
    VALUES (auth.uid(), v_l, 'undo_store_issue', 'raw_material_movements', o.id::text,
            jsonb_build_object('lugbe_issue', to_jsonb(o), 'kubwa_lines', v_lines, 'store_receipt', v_receipt),
            jsonb_build_object('returned_to_lugbe_store', o.quantity, 'lugbe_stock_after', v_after,
                               'taken_off_kubwa_store', GREATEST(v_added, 0),
                               'reason', 'Transaction cleared: 250 NEW BLOWN JUGS back to Lugbe Store (user, 2026-12-04)'));
    RAISE NOTICE 'Cleared % (%): 250 NEW BLOWN JUGS back in Lugbe Store (now %)%',
      to_char(o.created_at AT TIME ZONE 'Africa/Lagos', 'DD Mon HH24:MI'), o.reason, trim_scale(v_after),
      CASE WHEN v_added > 0 THEN ', ' || trim_scale(v_added) || ' taken off Kubwa Store' ELSE '' END;
    v_n := v_n + 1;
  END LOOP;
  IF v_n = 0 THEN
    RAISE NOTICE 'Nothing to clear: no Lugbe issue of 250 NEW BLOWN JUGS to Kubwa since 1 Dec is on record';
  END IF;
END $$;
