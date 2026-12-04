-- ============================================================================
-- Lugbe Store's 250 NEW BLOWN JUGS sent to Kubwa: back to Lugbe, cleared
-- (second pass, shows its result as a table)
-- ----------------------------------------------------------------------------
-- User (2026-12-04): "the 250 new blown jugs has not yet return to lugbe even
-- after running the sql" (20261204260000). That pass only reported by NOTICE
-- (not shown as a result in the SQL Editor) and left an issue alone when Kubwa
-- QC had already confirmed it. This pass:
--   * finds every Lugbe Store issue since 1 Dec of 250 of a "blown" jug
--     material that went to Kubwa -- issued_to_department 'kubwa', a reason
--     naming Kubwa, or the source of a Store -> Store receipt;
--   * finds all of its Kubwa side: the lines written with it (same reference,
--     same moment), the line of an accepted Store receipt, a QC "Rejected by
--     Quality Control" line back into Kubwa Store, the Store receipt and the
--     QC Received from Store line -- even if QC already CONFIRMED it, as long
--     as Kubwa QC still has those jugs unused;
--   * takes off Kubwa what was added there, deletes every line of it in both
--     factories, and puts the 250 back into Lugbe Store's material at the
--     cost they left with (not twice when Kubwa Store already sent it back --
--     then only the lines are removed);
--   * refuses (row says why, nothing changed) only if Kubwa already used the
--     jugs -- its Store or its QC has fewer than it received.
-- Ends with a result table: what was done, Lugbe's blown jug stock now, and
-- every blown-jug line / receipt still on record between the two factories.
-- Audit-logged. Safe to run again.
-- ============================================================================

CREATE TEMP TABLE IF NOT EXISTS _undo_report(n serial, what text, detail text) ON COMMIT PRESERVE ROWS;
TRUNCATE _undo_report;

DO $$
DECLARE
  v_l uuid := (SELECT id FROM factories WHERE code = 'lugbe');
  v_k uuid := (SELECT id FROM factories WHERE code = 'water');
  v_has_str boolean := to_regclass('public.store_transfer_receipts') IS NOT NULL;
  o raw_material_movements%ROWTYPE;
  v_src_ids uuid[] := '{}';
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
  v_ret_id uuid;
  v_ret raw_material_movements%ROWTYPE;
  v_qc record;
  v_qc_avail numeric;
  v_qc_need numeric;
  v_skip text;
  v_after numeric;
  v_when text;
  v_n int := 0;
BEGIN
  IF v_l IS NULL OR v_k IS NULL THEN
    INSERT INTO _undo_report(what, detail) VALUES ('Skipped', 'Lugbe or Kubwa factory missing');
    RETURN;
  END IF;
  IF v_has_str THEN
    EXECUTE 'SELECT COALESCE(array_agg(source_movement_id) FILTER (WHERE source_movement_id IS NOT NULL), ''{}'')
               FROM store_transfer_receipts WHERE from_factory_id = $1' INTO v_src_ids USING v_l;
  END IF;

  FOR o IN SELECT m.* FROM raw_material_movements m JOIN raw_materials rm ON rm.id = m.material_id
            WHERE m.factory_id = v_l AND rm.name ~* 'blown' AND m.quantity = 250
              AND m.movement_type IN ('issued', 'used_for_production')
              AND m.created_at >= TIMESTAMPTZ '2026-12-01 00:00+01'
              AND (m.issued_to_department = 'kubwa' OR m.reason ~* 'kubwa' OR m.id = ANY (v_src_ids))
            ORDER BY m.created_at LOOP
    v_when := to_char(o.created_at AT TIME ZONE 'Africa/Lagos', 'DD Mon HH24:MI') || ' — ' || COALESCE(o.reason, '');
    v_receipt := NULL; v_rec_id := NULL; v_rec_status := NULL; v_rec_mat := NULL; v_rec_at := NULL; v_ret_id := NULL;
    v_skip := NULL;

    -- Its Store -> Store receipt, if any.
    IF v_has_str THEN
      EXECUTE 'SELECT id, status, material_id, responded_at, to_jsonb(r) FROM store_transfer_receipts r
                WHERE source_movement_id = $1
                   OR (source_movement_id IS NULL AND from_factory_id = $2 AND quantity = $3
                       AND abs(extract(epoch FROM issued_at - $4)) < 120)
                ORDER BY (source_movement_id = $1) DESC NULLS LAST LIMIT 1'
        INTO v_rec_id, v_rec_status, v_rec_mat, v_rec_at, v_receipt USING o.id, v_l, o.quantity, o.created_at;
    END IF;
    -- Sent back by Kubwa Store: Lugbe already has the jugs back ('returned').
    IF v_rec_status = 'rejected' THEN
      SELECT id INTO v_ret_id FROM raw_material_movements
       WHERE factory_id = v_l AND material_id = o.material_id AND movement_type = 'returned'
         AND quantity = o.quantity AND reason ~ '^Sent back by .* Store'
         AND abs(extract(epoch FROM created_at - v_rec_at)) < 120
       LIMIT 1;
    END IF;

    -- Kubwa's lines of it.
    SELECT array_agg(m.id), COALESCE(jsonb_agg(to_jsonb(m)), '[]'::jsonb),
           COALESCE(SUM(CASE WHEN m.movement_type IN ('transferred', 'returned') THEN m.quantity ELSE -m.quantity END), 0),
           min(m.material_id::text)::uuid
      INTO v_kids, v_lines, v_added, v_kmat
      FROM raw_material_movements m
     WHERE m.factory_id = v_k AND m.quantity = o.quantity
       AND m.movement_type IN ('transferred', 'issued', 'used_for_production')
       AND ((m.reference IS NOT DISTINCT FROM o.reference AND abs(extract(epoch FROM m.created_at - o.created_at)) < 120)
            OR (v_rec_status = 'accepted' AND m.material_id = v_rec_mat AND m.movement_type = 'transferred'
                AND m.reason ~ '^Received from .* Store — accepted by'
                AND abs(extract(epoch FROM m.created_at - v_rec_at)) < 120));
    v_kmat := COALESCE(v_kmat, v_rec_mat);

    -- Kubwa QC's receipts on those lines.
    v_qc_need := 0;
    FOR v_qc IN SELECT * FROM qc_store_receipts WHERE movement_id = ANY (COALESCE(v_kids, '{}')) LOOP
      IF v_qc.status = 'confirmed' THEN
        v_qc_need := v_qc_need + v_qc.quantity;
      ELSIF v_qc.status = 'rejected' THEN
        -- QC sent it back into Kubwa Store: that line goes too.
        SELECT m.* INTO v_ret
          FROM raw_material_movements m
         WHERE m.factory_id = v_k AND m.material_id = v_qc.material_id AND m.movement_type = 'returned'
           AND m.quantity = v_qc.quantity AND m.reason ~ '^Rejected by Quality Control'
           AND NOT (m.id = ANY (v_kids))
           AND abs(extract(epoch FROM m.created_at - COALESCE(v_qc.rejected_at, m.created_at))) < 120
         ORDER BY m.created_at LIMIT 1;
        IF FOUND THEN
          v_kids := array_append(v_kids, v_ret.id);
          v_lines := v_lines || jsonb_build_array(to_jsonb(v_ret));
          v_added := v_added + v_ret.quantity;
        END IF;
      END IF;
      v_kmat := COALESCE(v_kmat, v_qc.material_id);
    END LOOP;

    -- Kubwa QC must still hold what it confirmed.
    IF v_qc_need > 0 THEN
      SELECT COALESCE((SELECT SUM(quantity) FROM qc_store_receipts
                        WHERE factory_id = v_k AND material_id = v_kmat AND status = 'confirmed'), 0)
           - COALESCE((SELECT SUM(quantity) FROM qc_store_usage
                        WHERE factory_id = v_k AND material_id = v_kmat), 0)
        INTO v_qc_avail;
      IF v_qc_avail < v_qc_need THEN
        v_skip := format('Kubwa QC confirmed %s and has only %s of them left (used) — nothing changed',
                         trim_scale(v_qc_need), trim_scale(v_qc_avail));
      END IF;
    END IF;
    -- Kubwa Store must still hold what it was given.
    IF v_skip IS NULL AND v_added > 0 THEN
      SELECT current_stock INTO v_kstock FROM raw_materials WHERE id = v_kmat FOR UPDATE;
      IF COALESCE(v_kstock, 0) < v_added THEN
        v_skip := format('Kubwa Store has only %s left of the %s it received (used) — nothing changed',
                         trim_scale(COALESCE(v_kstock, 0)), trim_scale(v_added));
      END IF;
    END IF;
    IF v_skip IS NOT NULL THEN
      INSERT INTO _undo_report(what, detail) VALUES ('NOT cleared: ' || v_when, v_skip);
      CONTINUE;
    END IF;

    -- Kubwa: stock off, lines off (QC Received from Store rows go with them), receipt off.
    IF v_added > 0 THEN
      UPDATE raw_materials
         SET current_stock = current_stock - v_added,
             current_value = GREATEST(current_value - v_added * COALESCE(o.unit_cost, 0), 0),
             updated_at = now()
       WHERE id = v_kmat;
    END IF;
    IF v_kids IS NOT NULL THEN
      DELETE FROM qc_store_receipts WHERE movement_id = ANY (v_kids);
      DELETE FROM raw_material_movements WHERE id = ANY (v_kids);
    END IF;
    IF v_rec_id IS NOT NULL THEN
      EXECUTE 'DELETE FROM store_transfer_receipts WHERE id = $1' USING v_rec_id;
    END IF;
    IF v_kmat IS NOT NULL
       AND NOT EXISTS (SELECT 1 FROM raw_material_movements WHERE material_id = v_kmat)
       AND NOT EXISTS (SELECT 1 FROM qc_store_receipts WHERE material_id = v_kmat)
       AND (SELECT COALESCE(current_stock, 0) = 0 AND COALESCE(opening_stock, 0) = 0 FROM raw_materials WHERE id = v_kmat) THEN
      BEGIN
        DELETE FROM raw_materials WHERE id = v_kmat;
      EXCEPTION WHEN foreign_key_violation THEN
        NULL;  -- used elsewhere: keep it at 0
      END;
    END IF;

    -- Lugbe: jugs back (unless Kubwa Store already sent them back), lines off.
    IF v_ret_id IS NOT NULL THEN
      DELETE FROM raw_material_movements WHERE id = v_ret_id;
      SELECT current_stock INTO v_after FROM raw_materials WHERE id = o.material_id;
    ELSIF v_rec_status = 'rejected' THEN
      -- Sent back but its line is gone: the stock is already back; leave it.
      SELECT current_stock INTO v_after FROM raw_materials WHERE id = o.material_id;
    ELSE
      UPDATE raw_materials
         SET current_stock = current_stock + o.quantity,
             current_value = current_value + o.quantity * COALESCE(o.unit_cost, 0),
             updated_at = now()
       WHERE id = o.material_id
      RETURNING current_stock INTO v_after;
    END IF;
    DELETE FROM raw_material_movements WHERE id = o.id;

    INSERT INTO audit_logs(user_id, factory_id, action, entity, entity_id, old_value, new_value)
    VALUES (auth.uid(), v_l, 'undo_store_issue', 'raw_material_movements', o.id::text,
            jsonb_build_object('lugbe_issue', to_jsonb(o), 'kubwa_lines', v_lines, 'store_receipt', v_receipt),
            jsonb_build_object('returned_to_lugbe_store', o.quantity, 'lugbe_stock_after', v_after,
                               'taken_off_kubwa_store', GREATEST(v_added, 0), 'taken_off_kubwa_qc', v_qc_need,
                               'reason', 'Transaction cleared: 250 blown jugs back to Lugbe Store (user, 2026-12-04, second pass)'));
    INSERT INTO _undo_report(what, detail)
    VALUES ('CLEARED: ' || v_when,
            format('250 back in Lugbe Store (now %s)%s%s', trim_scale(v_after),
                   CASE WHEN v_added > 0 THEN format('; %s taken off Kubwa Store', trim_scale(v_added)) ELSE '' END,
                   CASE WHEN v_qc_need > 0 THEN format('; %s taken off Kubwa QC', trim_scale(v_qc_need)) ELSE '' END));
    v_n := v_n + 1;
  END LOOP;

  IF v_n = 0 AND NOT EXISTS (SELECT 1 FROM _undo_report) THEN
    INSERT INTO _undo_report(what, detail)
    VALUES ('Nothing to clear', 'No Lugbe Store issue of 250 blown jugs to Kubwa since 1 Dec is on record');
  END IF;

  -- What is on record now, for checking.
  INSERT INTO _undo_report(what, detail)
  SELECT 'Lugbe Store stock: ' || rm.name, trim_scale(rm.current_stock) || ' ' || COALESCE(rm.unit, '')
    FROM raw_materials rm WHERE rm.factory_id = v_l AND rm.name ~* 'blown' ORDER BY rm.name;
  INSERT INTO _undo_report(what, detail)
  SELECT 'Kubwa Store stock: ' || rm.name, trim_scale(rm.current_stock) || ' ' || COALESCE(rm.unit, '')
    FROM raw_materials rm WHERE rm.factory_id = v_k AND rm.name ~* 'blown' ORDER BY rm.name;
  INSERT INTO _undo_report(what, detail)
  SELECT CASE WHEN m.factory_id = v_l THEN 'Lugbe line ' ELSE 'Kubwa line ' END
           || to_char(m.created_at AT TIME ZONE 'Africa/Lagos', 'DD Mon HH24:MI') || ': ' || rm.name,
         m.movement_type || ' ' || trim_scale(m.quantity) || COALESCE(' to ' || m.issued_to_department, '')
           || ' — ' || COALESCE(m.reason, '') || COALESCE(' [' || m.reference || ']', '')
    FROM raw_material_movements m JOIN raw_materials rm ON rm.id = m.material_id
   WHERE m.factory_id IN (v_l, v_k) AND rm.name ~* 'blown'
     AND m.created_at >= TIMESTAMPTZ '2026-12-01 00:00+01'
   ORDER BY m.created_at;
  INSERT INTO _undo_report(what, detail)
  SELECT 'Kubwa QC receipt ' || to_char(r.issued_at AT TIME ZONE 'Africa/Lagos', 'DD Mon HH24:MI') || ': ' || rm.name,
         r.status || ' ' || trim_scale(r.quantity)
    FROM qc_store_receipts r JOIN raw_materials rm ON rm.id = r.material_id
   WHERE r.factory_id = v_k AND rm.name ~* 'blown' AND r.issued_at >= TIMESTAMPTZ '2026-12-01 00:00+01';
  IF v_has_str THEN
    EXECUTE 'INSERT INTO _undo_report(what, detail)
             SELECT ''Store receipt '' || to_char(r.issued_at AT TIME ZONE ''Africa/Lagos'', ''DD Mon HH24:MI''), r.status || '' '' || trim_scale(r.quantity)
               FROM store_transfer_receipts r';
  END IF;
END $$;

SELECT what, detail FROM _undo_report ORDER BY n;
