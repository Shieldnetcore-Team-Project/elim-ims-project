-- ============================================================================
-- Lugbe: jug balances brought forward and owing records removed -- only
-- Cheers Benson owes 1
-- ----------------------------------------------------------------------------
-- User (2026-12-04), on QC > Dispenser Jug > Who holds jugs (Lugbe): "remove
-- all the balance brought forward and record of them owing any jug in the
-- system from this screenshot, nobody is owing any jug except cheers"
-- (earlier: "cheers benson owning 1 in lugbe as balance brought forward").
-- Screen: Cheers Benson b/f 100, 40 returned, 60 with him, 36 owing as Empty
-- Jug sold; LEE STORE 36, CATHOLIC CARITAS 25, MR. JOSEPH 5, OLLAN B
-- PHARMACY 5 (marketer's customers).
--
-- Replaces 20261204320000 (adjustments): its JUG-CLEAR lines are removed
-- first if it was run. Then, Lugbe only, jug types only:
--   1. Opening balances (b/f) of every marketer and customer / distributor /
--      office delivery are removed: their 'issue' / 'count' opening lines.
--   2. Customers / distributors / office delivery / marketers' customers
--      still holding jugs: every line that gave or took jugs from them is
--      taken off their name (the other side -- Warehouse, marketer -- keeps
--      its line, so no other count moves). Jugs sold to them (theirs to
--      keep) are not touched.
--   3. Marketers: postings and real returns stay. What Accounts would still
--      charge as Empty Jug sold (posted - unsold back - empties back, less
--      what is full on the van) is cleared by one line dated 3 Dec
--      (JUG-CLEAR, "not a physical return") -- leaving Cheers Benson owing
--      exactly 1 and everyone else 0. Full on the van is kept.
-- container_movements is append-only (trg_cm_immutable); it is lifted for
-- this run only. Everything removed is copied to audit_logs. Shows a result
-- table. Safe to run again.
-- ============================================================================

CREATE TEMP TABLE IF NOT EXISTS _undo_report(n serial, what text, detail text) ON COMMIT PRESERVE ROWS;
TRUNCATE _undo_report;

ALTER TABLE public.container_movements DISABLE TRIGGER trg_cm_immutable;

DO $$
DECLARE
  v_f uuid := (SELECT id FROM factories WHERE code = 'lugbe');
  v_type uuid;
  v_cheers uuid;
  v_note text := 'Jug balance cleared (user, 2026-12-04) -- not a physical return';
  v_at timestamptz := TIMESTAMPTZ '2026-12-03 23:00+01';
  v_removed jsonb;
  v_n int;
  r record;
  v_ret numeric;
BEGIN
  IF v_f IS NULL THEN
    INSERT INTO _undo_report(what, detail) VALUES ('Skipped', 'Lugbe factory missing');
    RETURN;
  END IF;
  CREATE TEMP TABLE IF NOT EXISTS _jt(id uuid) ON COMMIT DROP;
  TRUNCATE _jt;
  INSERT INTO _jt SELECT ct.id FROM container_types ct WHERE ct.factory_id = v_f AND ct.name ~* 'jug|dispenser';
  SELECT ct.id INTO v_type FROM container_types ct
   WHERE ct.factory_id = v_f AND ct.name ~* 'jug|dispenser'
   ORDER BY (ct.name ~* 'dispenser\s*jug') DESC, ct.active DESC,
            (SELECT count(*) FROM container_movements m WHERE m.container_type_id = ct.id) DESC
   LIMIT 1;
  SELECT id INTO v_cheers FROM sales_reps
   WHERE factory_id = v_f AND full_name ~* 'cheers' AND full_name ~* 'benson'
   ORDER BY (COALESCE(kind, 'rep') <> 'outlet') DESC LIMIT 1;

  -- 0. 20261204320000's adjustments, if it was run.
  WITH d AS (
    DELETE FROM container_movements
     WHERE factory_id = v_f AND reference = 'JUG-CLEAR' RETURNING *
  ) SELECT count(*), COALESCE(jsonb_agg(to_jsonb(d)), '[]') INTO v_n, v_removed FROM d;
  IF v_n > 0 THEN
    INSERT INTO audit_logs(user_id, factory_id, action, entity, entity_id, old_value, new_value)
    VALUES (auth.uid(), v_f, 'remove_jug_lines', 'container_movements', 'JUG-CLEAR', v_removed,
            jsonb_build_object('reason', 'Earlier clearing replaced (user, 2026-12-04)'));
  END IF;

  -- 1. Opening balances (b/f) of marketers and customers.
  WITH d AS (
    DELETE FROM container_movements m
     WHERE m.factory_id = v_f AND m.container_type_id IN (SELECT id FROM _jt)
       AND ((m.source = 'issue'
             AND ((m.to_type = 'sales_rep' AND m.from_type = 'external') OR (m.from_type = 'sales_rep' AND m.to_type = 'external')
                  OR (m.to_type = 'customer' AND m.from_type = 'external') OR (m.from_type = 'customer' AND m.to_type = 'external')))
         OR (m.source = 'count' AND m.sale_id IS NULL
             AND ((m.to_type = 'customer' AND m.from_type = 'external') OR (m.from_type = 'customer' AND m.to_type = 'external'))))
    RETURNING *
  ) SELECT count(*), COALESCE(jsonb_agg(to_jsonb(d)), '[]') INTO v_n, v_removed FROM d;
  INSERT INTO _undo_report(what, detail)
  VALUES ('Balances brought forward removed', v_n || ' opening line(s) of marketers and customers');
  IF v_n > 0 THEN
    INSERT INTO audit_logs(user_id, factory_id, action, entity, entity_id, old_value, new_value)
    VALUES (auth.uid(), v_f, 'remove_jug_lines', 'container_movements', 'opening balances', v_removed,
            jsonb_build_object('reason', 'Balances brought forward removed (user, 2026-12-04)'));
  END IF;

  -- 2. Customers still holding jugs: their lines taken off their name.
  FOR r IN
    SELECT t.hid, n.name, SUM(t.supplied + t.opening - t.unsold - t.empties - t.lost - t.sold_out) AS held
      FROM public._qc_jug_party_days(v_f) t
      JOIN public._qc_jug_party_names(v_f) n ON n.ht = t.ht AND n.hid = t.hid
     WHERE t.ht = 'customer'
     GROUP BY 1, 2
    HAVING SUM(t.supplied + t.opening - t.unsold - t.empties - t.lost - t.sold_out) <> 0
  LOOP
    SELECT COALESCE(jsonb_agg(to_jsonb(m)), '[]') INTO v_removed
      FROM container_movements m
     WHERE m.factory_id = v_f AND m.container_type_id IN (SELECT id FROM _jt)
       AND ((m.to_type = 'customer' AND m.to_id = r.hid) OR (m.from_type = 'customer' AND m.from_id = r.hid));
    -- Lines with outside on the other side mean nothing without the customer.
    DELETE FROM container_movements m
     WHERE m.factory_id = v_f AND m.container_type_id IN (SELECT id FROM _jt)
       AND ((m.to_type = 'customer' AND m.to_id = r.hid AND m.from_type = 'external')
         OR (m.from_type = 'customer' AND m.from_id = r.hid AND m.to_type = 'external'));
    UPDATE container_movements m SET to_type = 'external', to_id = NULL
     WHERE m.factory_id = v_f AND m.container_type_id IN (SELECT id FROM _jt)
       AND m.to_type = 'customer' AND m.to_id = r.hid;
    UPDATE container_movements m SET from_type = 'external', from_id = NULL
     WHERE m.factory_id = v_f AND m.container_type_id IN (SELECT id FROM _jt)
       AND m.from_type = 'customer' AND m.from_id = r.hid;
    INSERT INTO audit_logs(user_id, factory_id, action, entity, entity_id, old_value, new_value)
    VALUES (auth.uid(), v_f, 'remove_jug_lines', 'customer', r.hid::text, v_removed,
            jsonb_build_object('name', r.name, 'was_holding', r.held,
                               'reason', 'Record of owing jugs removed (user, 2026-12-04)'));
    INSERT INTO _undo_report(what, detail)
    VALUES ('REMOVED: ' || r.name, 'was holding ' || trim_scale(r.held) || ' → 0; '
              || jsonb_array_length(v_removed) || ' jug line(s) taken off their name');
  END LOOP;

  -- 3. Marketers: owing as Empty Jug sold -> 0 (Cheers Benson 1).
  FOR r IN
    WITH tot AS (
      SELECT x.hid,
             SUM(x.supplied + x.opening - x.unsold - x.empties - x.lost - x.sold_out) AS held,
             SUM(x.supplied - x.unsold - x.empties) AS rule_a,
             SUM(x.supplied - x.unsold) AS posted_less_unsold
        FROM public._qc_jug_party_days(v_f) x WHERE x.ht = 'sales_rep' GROUP BY 1
    ), jw AS (
      SELECT x.hid, GREATEST(SUM(x.bought), 0) AS q
        FROM public._qc_jug_party_days(v_f) x WHERE x.ht = 'sales_rep' GROUP BY 1
    ), van AS (
      SELECT rs.sales_rep_id AS hid, SUM(rs.quantity * pj.per_unit) AS q
        FROM rep_stock rs CROSS JOIN LATERAL public._product_jug(rs.product_id) pj GROUP BY 1
    )
    SELECT t.hid, n.name, t.held, t.rule_a,
           LEAST(GREATEST(COALESCE(v.q, 0) - COALESCE(j.q, 0), 0), GREATEST(t.posted_less_unsold, 0)) AS van_a
      FROM tot t
      JOIN public._qc_jug_party_names(v_f) n ON n.ht = 'sales_rep' AND n.hid = t.hid
      LEFT JOIN van v ON v.hid = t.hid
      LEFT JOIN jw j ON j.hid = t.hid
  LOOP
    v_ret := r.rule_a - r.van_a - CASE WHEN r.hid = v_cheers THEN 1 ELSE 0 END;
    IF v_ret > 0 THEN
      INSERT INTO container_movements(factory_id, container_type_id, from_type, from_id, to_type, quantity,
                                      source, reference, notes, created_by, created_at)
      VALUES (v_f, v_type, 'sales_rep', r.hid, 'external', v_ret, 'return', 'JUG-CLEAR', v_note, auth.uid(), v_at);
    ELSIF v_ret < 0 AND r.hid = v_cheers THEN
      -- Cheers Benson owes 1: put it back as owed if the record is short.
      INSERT INTO container_movements(factory_id, container_type_id, from_type, to_type, to_id, quantity,
                                      source, reference, notes, created_by, created_at)
      VALUES (v_f, v_type, 'external', 'sales_rep', r.hid, -v_ret, 'issue', 'JUG-CLEAR',
              'Balance brought forward: 1 jug owed (user, 2026-12-04)', auth.uid(), v_at);
    END IF;
    IF v_ret <> 0 OR r.held <> 0 THEN
      INSERT INTO _undo_report(what, detail)
      VALUES (CASE WHEN r.hid = v_cheers THEN 'OWES 1: ' ELSE 'Marketer: ' END || r.name,
              'owing as Empty Jug sold ' || trim_scale(GREATEST(r.rule_a - r.van_a, 0)) || ' → '
                || CASE WHEN r.hid = v_cheers THEN '1' ELSE '0' END
                || CASE WHEN r.van_a > 0 THEN '; ' || trim_scale(r.van_a) || ' full on the van kept' ELSE '' END);
      IF v_ret <> 0 THEN
        INSERT INTO audit_logs(user_id, factory_id, action, entity, entity_id, old_value, new_value)
        VALUES (auth.uid(), v_f, 'clear_jug_balance', 'sales_rep', r.hid::text,
                jsonb_build_object('name', r.name, 'with_them', r.held, 'owing_as_sold', GREATEST(r.rule_a - r.van_a, 0)),
                jsonb_build_object('cleared', v_ret, 'reason', v_note));
      END IF;
    END IF;
  END LOOP;

  IF v_cheers IS NULL THEN
    INSERT INTO _undo_report(what, detail) VALUES ('Note', 'Cheers Benson not found among Lugbe marketers');
  END IF;
END $$;

ALTER TABLE public.container_movements ENABLE TRIGGER trg_cm_immutable;

SELECT what, detail FROM _undo_report ORDER BY n;
