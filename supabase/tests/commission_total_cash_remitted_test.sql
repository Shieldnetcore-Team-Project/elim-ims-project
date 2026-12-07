-- Acceptance test: 20261207100000 -- commission on remittances + recovery.
INSERT INTO factories(id, code, name) VALUES ('f9e70000-0000-0000-0000-000000000001', 'ctcfac', 'CTC Factory');
INSERT INTO auth.users(id, email) VALUES ('a9e70000-0000-0000-0000-000000000001', 'admin@ctc');
INSERT INTO user_roles(user_id, role) VALUES ('a9e70000-0000-0000-0000-000000000001', 'super_admin') ON CONFLICT DO NOTHING;
INSERT INTO sales_reps(id, factory_id, full_name, status, kind, commission_tier) VALUES
  ('c9e70000-0000-0000-0000-000000000001', 'f9e70000-0000-0000-0000-000000000001', 'CTC Rep', 'active', 'rep', 'B');
INSERT INTO customers(id, factory_id, name, sales_rep_id, registered) VALUES
  ('b9e70000-0000-0000-0000-000000000001', 'f9e70000-0000-0000-0000-000000000001', 'CTC Customer', 'c9e70000-0000-0000-0000-000000000001', true),
  ('b9e70000-0000-0000-0000-000000000002', 'f9e70000-0000-0000-0000-000000000001', 'CTC Distributor', NULL, true);
SELECT set_config('test.uid', 'a9e70000-0000-0000-0000-000000000001', false);

CREATE OR REPLACE FUNCTION pg_temp.check(p_ok boolean, p_msg text) RETURNS void LANGUAGE plpgsql AS $$
BEGIN IF p_ok IS NOT TRUE THEN RAISE EXCEPTION 'ASSERTION FAILED: %', p_msg; END IF; END;
$$;

-- @@ Test 1: 9,800,000 remitted + 200,000 recovery against 11,000,000 = 90.91% -> band 90 -> 90,000 (89.09% -> 80,000 without)
DO $$
DECLARE f uuid := 'f9e70000-0000-0000-0000-000000000001'; a uuid := 'c9e70000-0000-0000-0000-000000000001';
  c uuid := 'b9e70000-0000-0000-0000-000000000001'; d uuid := 'b9e70000-0000-0000-0000-000000000002'; r record; s record;
BEGIN
  INSERT INTO rep_remittances(factory_id, sales_rep_id, amount, remittance_date, remittance_number)
  VALUES (f, a, 9800000, '2026-11-10', 'RM-CTC-1');
  INSERT INTO payments_received(factory_id, receipt_number, customer_id, amount, payment_method, payment_date, status) VALUES
    (f, 'RC-CTC-1', c, 200000, 'cash', '2026-11-12', 'confirmed'),
    (f, 'RC-CTC-2', c, 5000000, 'cash', '2026-11-13', 'reversed'),   -- reversed: not counted
    (f, 'RC-CTC-3', c, 7000, 'cash', '2026-12-01', 'confirmed'),     -- next month
    (f, 'RC-CTC-4', d, 3000000, 'cash', '2026-11-12', 'confirmed');  -- a distributor's, no marketer
  SELECT * INTO r FROM public.marketer_period_commission(f, '2026-11-01', '2026-11-30');
  PERFORM pg_temp.check(r.remitted = 10000000 AND r.recovery = 200000 AND r.achievement = 90.91
                        AND r.band = 90 AND r.commission = 90000, row_to_json(r)::text);
  SELECT * INTO s FROM public.marketer_monthly_tier_commission(f, '2026-11-01', '2026-11-30');
  PERFORM pg_temp.check(s.remitted = 10000000, row_to_json(s)::text);
  -- The sheet's Recovery column says the same.
  PERFORM pg_temp.check((SELECT SUM(recovery) FROM public.monthly_party_sheet(f, '2026-11-01', '2026-11-30')
                          WHERE party_id = a) = r.recovery, 'sheet and commission agree on recovery');
  PERFORM pg_temp.check((SELECT SUM(recovery) FROM public.marketer_period_commission(f, '2026-11-01', '2026-12-31')) = 207000, 'two months');
END $$;

-- @@ Test 2: nobody is assigned a status -- the month's total cash remitted decides it
DO $$
DECLARE x record; r record;
BEGIN
  FOR x IN SELECT * FROM (VALUES
      (0::numeric, NULL::text, 5500000::numeric, 0::numeric), (2749000, NULL, 5500000, 0),
      (2750000, 'C', 5500000, 22500), (4400000, 'C', 5500000, 36000), (5499000, 'C', 5500000, 40500),
      (5500000, 'B', 11000000, 50000), (9900000, 'B', 11000000, 90000),
      (11000000, 'A', 22000000, 100000), (22000000, 'A', 22000000, 200000), (30000000, 'A', 22000000, 200000)) v(amt, t, tg, c) LOOP
    SELECT * INTO r FROM public._commission_status(x.amt);
    PERFORM pg_temp.check(r.tier IS NOT DISTINCT FROM x.t AND r.target = x.tg AND r.commission = x.c, x.amt || ' -> ' || row_to_json(r)::text);
  END LOOP;
END $$;

-- @@ Test 3: a marketer with no status, or one set to A before, earns Status C; both pages agree
DO $$
DECLARE f uuid := 'f9e70000-0000-0000-0000-000000000001'; r record; s record; i int;
BEGIN
  INSERT INTO sales_reps(id, factory_id, full_name, status, kind, commission_tier) VALUES
    ('c9e70000-0000-0000-0000-000000000002', f, 'CTC None', 'active', 'rep', NULL),
    ('c9e70000-0000-0000-0000-000000000003', f, 'CTC Was A', 'active', 'rep', 'A');
  FOR i IN 2..3 LOOP
    INSERT INTO rep_remittances(factory_id, sales_rep_id, amount, remittance_date, remittance_number)
    VALUES (f, ('c9e70000-0000-0000-0000-00000000000' || i)::uuid, 3300000, '2026-11-10', 'RM-CTC-S' || i);
    SELECT * INTO r FROM public.marketer_period_commission(f, '2026-11-01', '2026-11-30') WHERE sales_rep_id = ('c9e70000-0000-0000-0000-00000000000' || i)::uuid;
    SELECT * INTO s FROM public.marketer_monthly_tier_commission(f, '2026-11-01', '2026-11-30') WHERE sales_rep_id = r.sales_rep_id;
    PERFORM pg_temp.check(r.tier = 'C' AND r.achievement = 60 AND r.commission = 27000, row_to_json(r)::text);
    PERFORM pg_temp.check(s.tier = 'C' AND s.achievement = 60 AND s.commission = 27000, row_to_json(s)::text);
  END LOOP;
END $$;
