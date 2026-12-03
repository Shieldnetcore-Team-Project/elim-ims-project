-- Acceptance test: 20261203230000 -- Lugbe shop opening stock for 1 Dec (75cl 109, 50cl 98, sachet 88).
INSERT INTO auth.users(id, email) VALUES ('a9d90000-0000-0000-0000-000000000001', 'admin@lbbf');
INSERT INTO user_roles(user_id, role) VALUES ('a9d90000-0000-0000-0000-000000000001', 'super_admin') ON CONFLICT DO NOTHING;
SELECT set_config('test.uid', 'a9d90000-0000-0000-0000-000000000001', false);
CREATE OR REPLACE FUNCTION pg_temp.check(p_ok boolean, p_msg text) RETURNS void LANGUAGE plpgsql AS $x$
BEGIN IF p_ok IS NOT TRUE THEN RAISE EXCEPTION 'ASSERTION FAILED: %', p_msg; END IF; END;
$x$;
UPDATE sales_reps SET status = 'inactive' WHERE kind = 'outlet' AND factory_id = (SELECT id FROM factories WHERE code = 'lugbe');
UPDATE products SET active = false, name = name || ' (old test)' WHERE factory_id = (SELECT id FROM factories WHERE code = 'lugbe')
   AND (name ILIKE '75cl%' OR name ILIKE '50cl%' OR name ILIKE 'sachet%');
INSERT INTO products(id, factory_id, name, unit, unit_price, current_stock)
SELECT 'b9d90000-0000-0000-0000-000000000075', id, '75cl Bottled Water', 'Pack', 2000, 0 FROM factories WHERE code = 'lugbe';
INSERT INTO products(id, factory_id, name, unit, unit_price, current_stock)
SELECT 'b9d90000-0000-0000-0000-000000000050', id, '50cl Bottled Water', 'Pack', 2650, 0 FROM factories WHERE code = 'lugbe';
INSERT INTO products(id, factory_id, name, unit, unit_price, current_stock)
SELECT 'b9d90000-0000-0000-0000-0000000000aa', id, 'Sachet Water', 'Bag', 300, 0 FROM factories WHERE code = 'lugbe';
INSERT INTO sales_reps(id, factory_id, full_name, status, kind)
SELECT 'c9d90000-0000-0000-0000-000000000001', id, 'Lugbe Shop', 'active', 'outlet' FROM factories WHERE code = 'lugbe';
-- 75cl: 40 in before 1 Dec, 30 in on 2 Dec, 10 sold on 2 Dec -> now 60
INSERT INTO rep_stock(factory_id, sales_rep_id, product_id, quantity)
SELECT id, 'c9d90000-0000-0000-0000-000000000001', 'b9d90000-0000-0000-0000-000000000075', 60 FROM factories WHERE code = 'lugbe';
INSERT INTO rep_stock_movements(factory_id, sales_rep_id, product_id, movement_type, quantity, created_at)
SELECT id, 'c9d90000-0000-0000-0000-000000000001', 'b9d90000-0000-0000-0000-000000000075', mt, q, ts::timestamptz
  FROM factories, (VALUES ('dispatch_in', 40, '2026-11-28 10:00 Africa/Lagos'), ('dispatch_in', 30, '2026-12-02 09:00 Africa/Lagos'),
                          ('sold', -10, '2026-12-02 12:00 Africa/Lagos')) v(mt, q, ts)
 WHERE code = 'lugbe';
-- 50cl: nothing before 1 Dec; 5 sold on 1 Dec from a 5 in that day -> now 0
INSERT INTO rep_stock(factory_id, sales_rep_id, product_id, quantity)
SELECT id, 'c9d90000-0000-0000-0000-000000000001', 'b9d90000-0000-0000-0000-000000000050', 0 FROM factories WHERE code = 'lugbe';
INSERT INTO rep_stock_movements(factory_id, sales_rep_id, product_id, movement_type, quantity, created_at)
SELECT id, 'c9d90000-0000-0000-0000-000000000001', 'b9d90000-0000-0000-0000-000000000050', mt, q, ts::timestamptz
  FROM factories, (VALUES ('dispatch_in', 5, '2026-12-01 09:00 Africa/Lagos'), ('sold', -5, '2026-12-01 12:00 Africa/Lagos')) v(mt, q, ts)
 WHERE code = 'lugbe';
-- Sachet: no stock row at all.

DO $$
DECLARE
  v_f uuid := (SELECT id FROM factories WHERE code = 'lugbe');
  v_outlet uuid;
  v_n int;
  v_line record;
  v_p products%ROWTYPE;
  v_open numeric;
  v_delta numeric;
  v_now numeric;
  v_at constant timestamptz := '2026-11-30 23:59:00 Africa/Lagos'::timestamptz;
  v_done jsonb := '[]'::jsonb;
  v_closed text;
BEGIN
  IF v_f IS NULL THEN RAISE EXCEPTION 'Lugbe Factory not found -- nothing changed'; END IF;

  SELECT count(*), min(id::text)::uuid INTO v_n, v_outlet
    FROM sales_reps WHERE factory_id = v_f AND kind = 'outlet' AND status = 'active';
  IF v_n <> 1 THEN
    RAISE NOTICE 'SKIPPED -- Lugbe has % active retail shops (expected 1); nothing changed', v_n;
    RETURN;
  END IF;

  FOR v_line IN SELECT * FROM (VALUES ('75cl%', '75cl Bottled Water', 109::numeric),
                                      ('50cl%', '50cl Bottled Water', 98::numeric),
                                      ('sachet%', 'Sachet Water', 88::numeric)) t(pat, label, qty) LOOP
    SELECT count(*) INTO v_n FROM products
     WHERE factory_id = v_f AND active AND product_type::text = 'finished'
       AND lower(regexp_replace(name, '[^a-zA-Z0-9.]', '', 'g')) LIKE v_line.pat;
    IF v_n <> 1 THEN
      RAISE NOTICE 'SKIPPED % -- % Lugbe products match (%)', v_line.label, v_n,
        (SELECT string_agg(name, ', ') FROM products WHERE factory_id = v_f AND active
            AND product_type::text = 'finished'
            AND lower(regexp_replace(name, '[^a-zA-Z0-9.]', '', 'g')) LIKE v_line.pat);
      CONTINUE;
    END IF;
    SELECT * INTO v_p FROM products
     WHERE factory_id = v_f AND active AND product_type::text = 'finished'
       AND lower(regexp_replace(name, '[^a-zA-Z0-9.]', '', 'g')) LIKE v_line.pat;

    -- Opening on 1 Dec as the day figures see it.
    SELECT COALESCE(SUM(quantity), 0) INTO v_open FROM rep_stock_movements
     WHERE sales_rep_id = v_outlet AND product_id = v_p.id
       AND (created_at AT TIME ZONE 'Africa/Lagos')::date < DATE '2026-12-01';
    v_delta := v_line.qty - v_open;
    IF v_delta = 0 THEN
      RAISE NOTICE '% already opens 1 Dec at % -- left alone', v_p.name, v_line.qty;
      CONTINUE;
    END IF;

    SELECT quantity INTO v_now FROM rep_stock WHERE sales_rep_id = v_outlet AND product_id = v_p.id FOR UPDATE;
    IF NOT FOUND THEN
      v_now := 0;
      INSERT INTO rep_stock(sales_rep_id, product_id, factory_id, quantity) VALUES (v_outlet, v_p.id, v_f, 0);
    END IF;
    IF v_now + v_delta < 0 THEN
      RAISE NOTICE 'SKIPPED % -- shop holds % now; taking the opening to % (change %) would leave it below 0',
        v_p.name, v_now, v_line.qty, v_delta;
      CONTINUE;
    END IF;

    UPDATE rep_stock SET quantity = v_now + v_delta, updated_at = now()
     WHERE sales_rep_id = v_outlet AND product_id = v_p.id;
    INSERT INTO rep_stock_movements(factory_id, sales_rep_id, product_id, movement_type, quantity, reference, reason,
                                    user_id, quantity_before, quantity_after, created_at)
    VALUES (v_f, v_outlet, v_p.id, 'adjustment', v_delta, 'BBF-20261201',
            'Balance brought forward -- opening 1 Dec 2026', auth.uid(), v_open, v_line.qty, v_at);
    v_done := v_done || jsonb_build_object('product', v_p.name, 'opening_was', v_open, 'opening', v_line.qty,
                                           'change', v_delta, 'stock_was', v_now, 'stock_now', v_now + v_delta);
    RAISE NOTICE '%: opening 1 Dec % -> % (change %); shop stock now % -> %',
      v_p.name, v_open, v_line.qty, v_delta, v_now, v_now + v_delta;
  END LOOP;

  IF jsonb_array_length(v_done) > 0 THEN
    INSERT INTO audit_logs(user_id, factory_id, action, entity, entity_id, new_value)
    VALUES (auth.uid(), v_f, 'shop_stock_bbf', 'sales_reps', v_outlet::text,
            jsonb_build_object('reference', 'BBF-20261201', 'opening_date', '2026-12-01', 'lines', v_done));

    SELECT string_agg(r.close_date::text, ', ' ORDER BY r.close_date) INTO v_closed
      FROM outlet_day_reconciliations r
     WHERE r.sales_rep_id = v_outlet AND r.close_date >= DATE '2026-12-01';
    IF v_closed IS NOT NULL THEN
      RAISE NOTICE 'Note: the shop already has cash-ups saved for % -- their saved stock figures were taken before this balance', v_closed;
    END IF;
  END IF;
END $$;

-- Run again: nothing changes.
DO $$
DECLARE
  v_f uuid := (SELECT id FROM factories WHERE code = 'lugbe');
  v_outlet uuid;
  v_n int;
  v_line record;
  v_p products%ROWTYPE;
  v_open numeric;
  v_delta numeric;
  v_now numeric;
  v_at constant timestamptz := '2026-11-30 23:59:00 Africa/Lagos'::timestamptz;
  v_done jsonb := '[]'::jsonb;
  v_closed text;
BEGIN
  IF v_f IS NULL THEN RAISE EXCEPTION 'Lugbe Factory not found -- nothing changed'; END IF;

  SELECT count(*), min(id::text)::uuid INTO v_n, v_outlet
    FROM sales_reps WHERE factory_id = v_f AND kind = 'outlet' AND status = 'active';
  IF v_n <> 1 THEN
    RAISE NOTICE 'SKIPPED -- Lugbe has % active retail shops (expected 1); nothing changed', v_n;
    RETURN;
  END IF;

  FOR v_line IN SELECT * FROM (VALUES ('75cl%', '75cl Bottled Water', 109::numeric),
                                      ('50cl%', '50cl Bottled Water', 98::numeric),
                                      ('sachet%', 'Sachet Water', 88::numeric)) t(pat, label, qty) LOOP
    SELECT count(*) INTO v_n FROM products
     WHERE factory_id = v_f AND active AND product_type::text = 'finished'
       AND lower(regexp_replace(name, '[^a-zA-Z0-9.]', '', 'g')) LIKE v_line.pat;
    IF v_n <> 1 THEN
      RAISE NOTICE 'SKIPPED % -- % Lugbe products match (%)', v_line.label, v_n,
        (SELECT string_agg(name, ', ') FROM products WHERE factory_id = v_f AND active
            AND product_type::text = 'finished'
            AND lower(regexp_replace(name, '[^a-zA-Z0-9.]', '', 'g')) LIKE v_line.pat);
      CONTINUE;
    END IF;
    SELECT * INTO v_p FROM products
     WHERE factory_id = v_f AND active AND product_type::text = 'finished'
       AND lower(regexp_replace(name, '[^a-zA-Z0-9.]', '', 'g')) LIKE v_line.pat;

    -- Opening on 1 Dec as the day figures see it.
    SELECT COALESCE(SUM(quantity), 0) INTO v_open FROM rep_stock_movements
     WHERE sales_rep_id = v_outlet AND product_id = v_p.id
       AND (created_at AT TIME ZONE 'Africa/Lagos')::date < DATE '2026-12-01';
    v_delta := v_line.qty - v_open;
    IF v_delta = 0 THEN
      RAISE NOTICE '% already opens 1 Dec at % -- left alone', v_p.name, v_line.qty;
      CONTINUE;
    END IF;

    SELECT quantity INTO v_now FROM rep_stock WHERE sales_rep_id = v_outlet AND product_id = v_p.id FOR UPDATE;
    IF NOT FOUND THEN
      v_now := 0;
      INSERT INTO rep_stock(sales_rep_id, product_id, factory_id, quantity) VALUES (v_outlet, v_p.id, v_f, 0);
    END IF;
    IF v_now + v_delta < 0 THEN
      RAISE NOTICE 'SKIPPED % -- shop holds % now; taking the opening to % (change %) would leave it below 0',
        v_p.name, v_now, v_line.qty, v_delta;
      CONTINUE;
    END IF;

    UPDATE rep_stock SET quantity = v_now + v_delta, updated_at = now()
     WHERE sales_rep_id = v_outlet AND product_id = v_p.id;
    INSERT INTO rep_stock_movements(factory_id, sales_rep_id, product_id, movement_type, quantity, reference, reason,
                                    user_id, quantity_before, quantity_after, created_at)
    VALUES (v_f, v_outlet, v_p.id, 'adjustment', v_delta, 'BBF-20261201',
            'Balance brought forward -- opening 1 Dec 2026', auth.uid(), v_open, v_line.qty, v_at);
    v_done := v_done || jsonb_build_object('product', v_p.name, 'opening_was', v_open, 'opening', v_line.qty,
                                           'change', v_delta, 'stock_was', v_now, 'stock_now', v_now + v_delta);
    RAISE NOTICE '%: opening 1 Dec % -> % (change %); shop stock now % -> %',
      v_p.name, v_open, v_line.qty, v_delta, v_now, v_now + v_delta;
  END LOOP;

  IF jsonb_array_length(v_done) > 0 THEN
    INSERT INTO audit_logs(user_id, factory_id, action, entity, entity_id, new_value)
    VALUES (auth.uid(), v_f, 'shop_stock_bbf', 'sales_reps', v_outlet::text,
            jsonb_build_object('reference', 'BBF-20261201', 'opening_date', '2026-12-01', 'lines', v_done));

    SELECT string_agg(r.close_date::text, ', ' ORDER BY r.close_date) INTO v_closed
      FROM outlet_day_reconciliations r
     WHERE r.sales_rep_id = v_outlet AND r.close_date >= DATE '2026-12-01';
    IF v_closed IS NOT NULL THEN
      RAISE NOTICE 'Note: the shop already has cash-ups saved for % -- their saved stock figures were taken before this balance', v_closed;
    END IF;
  END IF;
END $$;

DO $x$
DECLARE s75 numeric; s50 numeric; ssa numeric; n int; o75 numeric; o50 numeric; osa numeric;
BEGIN
  SELECT quantity INTO s75 FROM rep_stock WHERE sales_rep_id = 'c9d90000-0000-0000-0000-000000000001' AND product_id = 'b9d90000-0000-0000-0000-000000000075';
  SELECT quantity INTO s50 FROM rep_stock WHERE sales_rep_id = 'c9d90000-0000-0000-0000-000000000001' AND product_id = 'b9d90000-0000-0000-0000-000000000050';
  SELECT quantity INTO ssa FROM rep_stock WHERE sales_rep_id = 'c9d90000-0000-0000-0000-000000000001' AND product_id = 'b9d90000-0000-0000-0000-0000000000aa';
  -- 75cl: opening 109, +30 -10 since -> 129; 50cl: 98 +5 -5 -> 98; sachet 88
  PERFORM pg_temp.check(s75 = 129 AND s50 = 98 AND ssa = 88, s75 || ' ' || s50 || ' ' || ssa);
  SELECT count(*) INTO n FROM rep_stock_movements WHERE reference = 'BBF-20261201' AND sales_rep_id = 'c9d90000-0000-0000-0000-000000000001';
  PERFORM pg_temp.check(n = 3, 'moves ' || n);
  SELECT (x->>'opening')::numeric INTO o75 FROM jsonb_array_elements(public._outlet_day_figures('c9d90000-0000-0000-0000-000000000001', '2026-12-01')->'products') x WHERE x->>'name' = '75cl Bottled Water';
  SELECT (x->>'opening')::numeric INTO o50 FROM jsonb_array_elements(public._outlet_day_figures('c9d90000-0000-0000-0000-000000000001', '2026-12-01')->'products') x WHERE x->>'name' = '50cl Bottled Water';
  SELECT (x->>'opening')::numeric INTO osa FROM jsonb_array_elements(public._outlet_day_figures('c9d90000-0000-0000-0000-000000000001', '2026-12-01')->'products') x WHERE x->>'name' = 'Sachet Water';
  PERFORM pg_temp.check(o75 = 109 AND o50 = 98 AND osa = 88, 'day figures opening ' || o75 || ' ' || o50 || ' ' || osa);
END $x$;
