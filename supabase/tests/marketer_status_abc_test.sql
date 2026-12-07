-- Acceptance test: 20261203180000 -- marketer statuses A, B and C.
INSERT INTO factories(id, code, name) VALUES ('f9d50000-0000-0000-0000-000000000001', 'abcfac', 'ABC Factory');
INSERT INTO auth.users(id, email) VALUES ('a9d50000-0000-0000-0000-000000000001', 'admin@abc');
INSERT INTO user_roles(user_id, role) VALUES ('a9d50000-0000-0000-0000-000000000001', 'super_admin') ON CONFLICT DO NOTHING;
INSERT INTO auth.users(id, email) VALUES ('a9d50000-0000-0000-0000-000000000002', 'nobody@abc');
INSERT INTO sales_reps(id, factory_id, full_name, status, kind) VALUES
  ('c9d50000-0000-0000-0000-000000000001', 'f9d50000-0000-0000-0000-000000000001', 'ABC Charlie', 'active', 'rep');
SELECT set_config('test.uid', 'a9d50000-0000-0000-0000-000000000001', false);

CREATE OR REPLACE FUNCTION pg_temp.check(p_ok boolean, p_msg text) RETURNS void LANGUAGE plpgsql AS $$
BEGIN IF p_ok IS NOT TRUE THEN RAISE EXCEPTION 'ASSERTION FAILED: %', p_msg; END IF; END;
$$;

-- @@ Test 1: Status C can still be saved; 5,400,000 remitted earns Status C at 90% (20261207100000)
DO $$
DECLARE r record; f uuid := 'f9d50000-0000-0000-0000-000000000001'; m uuid := 'c9d50000-0000-0000-0000-000000000001';
BEGIN
  PERFORM public.set_marketer_commission_tier(m, 'c');
  PERFORM pg_temp.check((SELECT commission_tier FROM sales_reps WHERE id = m) = 'C', 'tier C saved');
  INSERT INTO stock_dispatches(factory_id, sales_rep_id, dispatch_date, total_value, dispatch_number)
  VALUES (f, m, CURRENT_DATE, 6000000, 'ABC-D-1');
  INSERT INTO rep_remittances(factory_id, sales_rep_id, amount, remittance_date, remittance_number)
  VALUES (f, m, 5400000, CURRENT_DATE, 'ABC-R-1');
  SELECT * INTO r FROM public.marketer_monthly_tier_commission(f, CURRENT_DATE, CURRENT_DATE) WHERE sales_rep_id = m;
  PERFORM pg_temp.check(r.tier = 'C' AND r.target = 5500000 AND r.commission = 40500, 'monthly C: ' || row_to_json(r)::text);
  SELECT * INTO r FROM public.marketer_period_commission(f, CURRENT_DATE, CURRENT_DATE) WHERE sales_rep_id = m;
  PERFORM pg_temp.check(r.target = 5500000 AND r.achievement = 98.18, 'remittance C: ' || row_to_json(r)::text);
END $$;

-- @@ Test 2: a bad status and a user without rights are refused
DO $$
DECLARE ok boolean;
BEGIN
  BEGIN PERFORM public.set_marketer_commission_tier('c9d50000-0000-0000-0000-000000000001', 'D'); ok := false;
  EXCEPTION WHEN others THEN ok := true; END;
  PERFORM pg_temp.check(ok, 'status D refused');
  PERFORM set_config('test.uid', 'a9d50000-0000-0000-0000-000000000002', false);
  BEGIN PERFORM public.set_marketer_commission_tier('c9d50000-0000-0000-0000-000000000001', 'A'); ok := false;
  EXCEPTION WHEN others THEN ok := SQLERRM LIKE '%Insufficient%'; END;
  PERFORM pg_temp.check(ok, 'no rights refused');
END $$;

-- @@ Test 3: commission due = status commission x band (Status A, 50.09% -> 100,000)
DO $$
DECLARE r record; f uuid := 'f9d50000-0000-0000-0000-000000000001';
BEGIN
  PERFORM set_config('test.uid', 'a9d50000-0000-0000-0000-000000000001', false);
  INSERT INTO sales_reps(id, factory_id, full_name, status, kind, commission_tier) VALUES
    ('c9d50000-0000-0000-0000-000000000002', f, 'ABC Alpha', 'active', 'rep', 'A');
  INSERT INTO rep_remittances(factory_id, sales_rep_id, amount, remittance_date, remittance_number)
  VALUES (f, 'c9d50000-0000-0000-0000-000000000002', 11019900, CURRENT_DATE, 'ABC-R-2');
  SELECT * INTO r FROM public.marketer_period_commission(f, CURRENT_DATE, CURRENT_DATE)
   WHERE sales_rep_id = 'c9d50000-0000-0000-0000-000000000002';
  PERFORM pg_temp.check(r.achievement = 50.09 AND r.band = 50 AND r.full_commission = 200000 AND r.commission = 100000,
                        'A at 50.09%: ' || row_to_json(r)::text);
  -- Status C at 98.18% -> band 90 -> 40,500
  SELECT * INTO r FROM public.marketer_period_commission(f, CURRENT_DATE, CURRENT_DATE)
   WHERE sales_rep_id = 'c9d50000-0000-0000-0000-000000000001';
  PERFORM pg_temp.check(r.commission = 40500, 'C at 98%: ' || row_to_json(r)::text);
END $$;
