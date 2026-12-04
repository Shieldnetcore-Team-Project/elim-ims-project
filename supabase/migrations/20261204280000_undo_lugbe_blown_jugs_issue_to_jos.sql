-- ============================================================================
-- Undo Lugbe Store's 250 NEW BLOWN JUGS issued to Jos on 4 Dec, clear it off
-- ----------------------------------------------------------------------------
-- User (2026-12-04): "reverse the 250 send to kubwa store to lugbe and clear
-- the transaction from the system". 20261204270000's result table showed the
-- 250 were never sent to Kubwa: Lugbe line 04 Dec 16:50, NEW BLOWN JUGS,
-- issued 250 to jos -- "Issued to Jos -- collected by Steven" (Lugbe Store
-- 1006 -> 756). An issue to Jos writes only that one Lugbe line (nothing on
-- the Jos side), so: the line is deleted and the 250 go back into Lugbe
-- Store's NEW BLOWN JUGS at the cost they left with. Refused unless exactly
-- one such line is found. Audit-logged. Shows a result table. Safe to run
-- again (finds nothing left).
-- ============================================================================

CREATE TEMP TABLE IF NOT EXISTS _undo_report(n serial, what text, detail text) ON COMMIT PRESERVE ROWS;
TRUNCATE _undo_report;

DO $$
DECLARE
  v_l uuid := (SELECT id FROM factories WHERE code = 'lugbe');
  v_cnt int;
  o raw_material_movements%ROWTYPE;
  v_after numeric;
BEGIN
  SELECT count(*) INTO v_cnt
    FROM raw_material_movements m JOIN raw_materials rm ON rm.id = m.material_id
   WHERE m.factory_id = v_l AND rm.name ~* 'blown' AND m.quantity = 250
     AND m.issued_to_department = 'jos'
     AND (m.created_at AT TIME ZONE 'Africa/Lagos')::date = DATE '2026-12-04';

  IF v_cnt = 0 THEN
    INSERT INTO _undo_report(what, detail) VALUES ('Nothing to clear', 'No Lugbe issue of 250 blown jugs to Jos on 4 Dec is on record (already done)');
  ELSIF v_cnt > 1 THEN
    INSERT INTO _undo_report(what, detail) VALUES ('NOT cleared', v_cnt || ' such issues found — nothing changed');
  ELSE
    SELECT m.* INTO o
      FROM raw_material_movements m JOIN raw_materials rm ON rm.id = m.material_id
     WHERE m.factory_id = v_l AND rm.name ~* 'blown' AND m.quantity = 250
       AND m.issued_to_department = 'jos'
       AND (m.created_at AT TIME ZONE 'Africa/Lagos')::date = DATE '2026-12-04'
     FOR UPDATE;

    UPDATE raw_materials
       SET current_stock = current_stock + o.quantity,
           current_value = current_value + o.quantity * COALESCE(o.unit_cost, 0),
           updated_at = now()
     WHERE id = o.material_id
    RETURNING current_stock INTO v_after;
    DELETE FROM raw_material_movements WHERE id = o.id;

    INSERT INTO audit_logs(user_id, factory_id, action, entity, entity_id, old_value, new_value)
    VALUES (auth.uid(), v_l, 'undo_store_issue', 'raw_material_movements', o.id::text, to_jsonb(o),
            jsonb_build_object('returned_to_lugbe_store', o.quantity, 'lugbe_stock_after', v_after,
                               'reason', 'Transaction cleared: 250 NEW BLOWN JUGS issued to Jos back to Lugbe Store (user, 2026-12-04)'));
    INSERT INTO _undo_report(what, detail)
    VALUES ('CLEARED: ' || to_char(o.created_at AT TIME ZONE 'Africa/Lagos', 'DD Mon HH24:MI') || ' — ' || COALESCE(o.reason, ''),
            '250 back in Lugbe Store (now ' || trim_scale(v_after) || ')');
  END IF;

  INSERT INTO _undo_report(what, detail)
  SELECT 'Lugbe Store stock: ' || rm.name, trim_scale(rm.current_stock) || ' ' || COALESCE(rm.unit, '')
    FROM raw_materials rm WHERE rm.factory_id = v_l AND rm.name ~* 'blown' ORDER BY rm.name;
  INSERT INTO _undo_report(what, detail)
  SELECT 'Lugbe line ' || to_char(m.created_at AT TIME ZONE 'Africa/Lagos', 'DD Mon HH24:MI') || ': ' || rm.name,
         m.movement_type || ' ' || trim_scale(m.quantity) || COALESCE(' to ' || m.issued_to_department, '')
           || ' — ' || COALESCE(m.reason, '')
    FROM raw_material_movements m JOIN raw_materials rm ON rm.id = m.material_id
   WHERE m.factory_id = v_l AND rm.name ~* 'blown' AND m.created_at >= TIMESTAMPTZ '2026-12-01 00:00+01'
   ORDER BY m.created_at;
END $$;

SELECT what, detail FROM _undo_report ORDER BY n;
