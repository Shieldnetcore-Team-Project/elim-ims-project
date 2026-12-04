-- ============================================================================
-- Lugbe: jugs owed cleared -- only Cheers Benson holds 1 (brought forward)
-- ----------------------------------------------------------------------------
-- User (2026-12-04), on QC > Dispenser Jug > Who holds jugs (Lugbe, 4 Dec):
-- "clear this jug owing from this screenshot, nobody is owing jug except
-- cheers benson owning 1 in lugbe as balance brought forward". The screen
-- showed Cheers Benson 60 with him / 36 owing as Empty Jug sold, LEE STORE
-- 36, CATHOLIC CARITAS 25, MR. JOSEPH 5, OLLAN B PHARMACY 5, PRINCE EBEANO
-- GUDU -1, Ezra Daniel 25 (all 25 full on his van -- real stock, kept).
--
-- The jug ledger is append-only, so each person gets one adjustment today
-- (noted "Jug balance cleared"), Lugbe only:
--   * Marketers: what Accounts charge as Empty Jug sold (posted - unsold
--     back - empties back, less what is full on the van) is cleared with a
--     'return' to outside -- it clears the charge in Accounts too; it is NOT
--     a physical return (QC stock is not touched). Then an opening
--     adjustment ('issue') leaves them holding exactly what is full on their
--     van, plus 1 for Cheers Benson.
--   * Customers / distributors / office delivery: an opening adjustment
--     ('count') brings what they hold to 0.
-- Shows a result table (before -> after). Audit-logged. Safe to run again
-- (nothing left to adjust).
-- ============================================================================

CREATE TEMP TABLE IF NOT EXISTS _undo_report(n serial, what text, detail text) ON COMMIT PRESERVE ROWS;
TRUNCATE _undo_report;

DO $$
DECLARE
  v_f uuid := (SELECT id FROM factories WHERE code = 'lugbe');
  v_type uuid;
  v_note text := 'Jug balance cleared (user, 2026-12-04) -- not a physical movement';
  r record;
  v_target numeric;
  v_ret numeric;
  v_adj numeric;
  v_n int := 0;
  v_cheers uuid;
BEGIN
  IF v_f IS NULL THEN
    INSERT INTO _undo_report(what, detail) VALUES ('Skipped', 'Lugbe factory missing');
    RETURN;
  END IF;
  -- The jug type these adjustments are booked on: Lugbe's dispenser jug.
  SELECT ct.id INTO v_type
    FROM container_types ct
   WHERE ct.factory_id = v_f AND ct.name ~* 'jug|dispenser'
   ORDER BY (ct.name ~* 'dispenser\s*jug') DESC, ct.active DESC,
            (SELECT count(*) FROM container_movements m WHERE m.container_type_id = ct.id) DESC
   LIMIT 1;
  IF v_type IS NULL THEN
    INSERT INTO _undo_report(what, detail) VALUES ('Skipped', 'Lugbe has no jug type');
    RETURN;
  END IF;
  SELECT id INTO v_cheers FROM sales_reps
   WHERE factory_id = v_f AND full_name ~* 'cheers' AND full_name ~* 'benson'
   ORDER BY (COALESCE(kind, 'rep') <> 'outlet') DESC LIMIT 1;

  FOR r IN
    WITH tot AS (
      SELECT x.ht, x.hid,
             SUM(x.supplied + x.opening - x.unsold - x.empties - x.lost - x.sold_out) AS held,
             SUM(x.supplied - x.unsold - x.empties) AS rule_a,
             SUM(x.supplied - x.unsold) AS posted_less_unsold
        FROM public._qc_jug_party_days(v_f) x GROUP BY 1, 2
    ), jw AS (
      SELECT x.hid, GREATEST(SUM(x.bought), 0) AS q
        FROM public._qc_jug_party_days(v_f) x WHERE x.ht = 'sales_rep' GROUP BY 1
    ), van AS (
      SELECT rs.sales_rep_id AS hid, SUM(rs.quantity * pj.per_unit) AS q
        FROM rep_stock rs CROSS JOIN LATERAL public._product_jug(rs.product_id) pj GROUP BY 1
    )
    SELECT t.ht, t.hid, n.name, t.held,
           CASE WHEN t.ht = 'sales_rep'
                THEN LEAST(GREATEST(COALESCE(v.q, 0) - COALESCE(j.q, 0), 0), GREATEST(t.posted_less_unsold, 0))
                ELSE 0 END AS van_a,
           CASE WHEN t.ht = 'sales_rep'
                THEN LEAST(GREATEST(COALESCE(v.q, 0) - COALESCE(j.q, 0), 0), GREATEST(t.held, 0))
                ELSE 0 END AS full_q,
           t.rule_a
      FROM tot t
      JOIN public._qc_jug_party_names(v_f) n ON n.ht = t.ht AND n.hid = t.hid
      LEFT JOIN van v ON t.ht = 'sales_rep' AND v.hid = t.hid
      LEFT JOIN jw j ON t.ht = 'sales_rep' AND j.hid = t.hid
     ORDER BY t.ht DESC, n.name
  LOOP
    v_ret := 0; v_adj := 0;
    IF r.ht = 'sales_rep' THEN
      -- Owing as Empty Jug sold -> 0.
      v_ret := GREATEST(r.rule_a - r.van_a, 0);
      v_target := r.full_q + CASE WHEN r.hid = v_cheers THEN 1 ELSE 0 END;
      v_adj := v_target - (r.held - v_ret);
      IF v_ret > 0 THEN
        INSERT INTO container_movements(factory_id, container_type_id, from_type, from_id, to_type, quantity,
                                        source, reference, notes, created_by)
        VALUES (v_f, v_type, 'sales_rep', r.hid, 'external', v_ret, 'return', 'JUG-CLEAR', v_note, auth.uid());
      END IF;
      IF v_adj > 0 THEN
        INSERT INTO container_movements(factory_id, container_type_id, from_type, to_type, to_id, quantity,
                                        source, reference, notes, created_by)
        VALUES (v_f, v_type, 'external', 'sales_rep', r.hid, v_adj, 'issue', 'JUG-CLEAR', v_note, auth.uid());
      ELSIF v_adj < 0 THEN
        INSERT INTO container_movements(factory_id, container_type_id, from_type, from_id, to_type, quantity,
                                        source, reference, notes, created_by)
        VALUES (v_f, v_type, 'sales_rep', r.hid, 'external', -v_adj, 'issue', 'JUG-CLEAR', v_note, auth.uid());
      END IF;
    ELSE
      v_target := 0;
      v_adj := v_target - r.held;
      IF v_adj > 0 THEN
        INSERT INTO container_movements(factory_id, container_type_id, from_type, to_type, to_id, quantity,
                                        source, reference, notes, created_by)
        VALUES (v_f, v_type, 'external', 'customer', r.hid, v_adj, 'count', 'JUG-CLEAR', v_note, auth.uid());
      ELSIF v_adj < 0 THEN
        INSERT INTO container_movements(factory_id, container_type_id, from_type, from_id, to_type, quantity,
                                        source, reference, notes, created_by)
        VALUES (v_f, v_type, 'customer', r.hid, 'external', -v_adj, 'count', 'JUG-CLEAR', v_note, auth.uid());
      END IF;
    END IF;

    IF v_ret <> 0 OR v_adj <> 0 THEN
      INSERT INTO audit_logs(user_id, factory_id, action, entity, entity_id, old_value, new_value)
      VALUES (auth.uid(), v_f, 'clear_jug_balance', r.ht, r.hid::text,
              jsonb_build_object('name', r.name, 'with_them', r.held, 'owing_as_sold', GREATEST(r.rule_a - r.van_a, 0),
                                 'full_on_van', r.full_q),
              jsonb_build_object('with_them', v_target, 'owing_as_sold', 0, 'cleared_return', v_ret,
                                 'opening_adjustment', v_adj, 'reason', v_note));
      INSERT INTO _undo_report(what, detail)
      VALUES ('CLEARED: ' || r.name,
              'with them ' || trim_scale(r.held) || ' → ' || trim_scale(v_target)
                || CASE WHEN r.ht = 'sales_rep'
                        THEN '; owing as Empty Jug sold ' || trim_scale(GREATEST(r.rule_a - r.van_a, 0)) || ' → 0'
                             || CASE WHEN r.full_q > 0 THEN '; ' || trim_scale(r.full_q) || ' full on the van kept' ELSE '' END
                        ELSE '' END);
      v_n := v_n + 1;
    ELSIF r.held <> 0 THEN
      INSERT INTO _undo_report(what, detail)
      VALUES ('Kept: ' || r.name, 'with them ' || trim_scale(r.held)
                || CASE WHEN r.full_q > 0 THEN ' (full on the van, not owed)' ELSE '' END);
    END IF;
  END LOOP;

  IF v_cheers IS NULL THEN
    INSERT INTO _undo_report(what, detail) VALUES ('Note', 'Cheers Benson not found among Lugbe marketers -- nobody kept at 1');
  END IF;
  IF v_n = 0 THEN
    INSERT INTO _undo_report(what, detail) VALUES ('Nothing to clear', 'Lugbe jug balances are already as asked');
  END IF;
END $$;

SELECT what, detail FROM _undo_report ORDER BY n;
