-- ============================================================================
-- Acceptance tests: monthly commission on remittances against the monthly
-- target (20261203140000_marketer_period_commission.sql). Runs as an admin.
-- ============================================================================

INSERT INTO factories(id, code, name) VALUES ('f9d20000-0000-0000-0000-000000000001', 'mpfac', 'MP Factory');
INSERT INTO auth.users(id, email) VALUES ('a9d20000-0000-0000-0000-000000000001', 'admin@mp');
DELETE FROM user_roles WHERE user_id = 'a9d20000-0000-0000-0000-000000000001';
INSERT INTO user_roles(user_id, role) VALUES ('a9d20000-0000-0000-0000-000000000001', 'super_admin');
INSERT INTO sales_reps(id, factory_id, full_name, status, kind, commission_tier) VALUES
  ('c9d20000-0000-0000-0000-000000000001', 'f9d20000-0000-0000-0000-000000000001', 'MP Alpha', 'active', 'rep', NULL),
  ('c9d20000-0000-0000-0000-000000000002', 'f9d20000-0000-0000-0000-000000000001', 'MP Beta', 'active', 'rep', 'B'),
  ('c9d20000-0000-0000-0000-000000000003', 'f9d20000-0000-0000-0000-000000000001', 'MP Idle', 'active', 'rep', 'A');
SELECT set_config('test.uid', 'a9d20000-0000-0000-0000-000000000001', false);

CREATE OR REPLACE FUNCTION pg_temp.check(p_ok boolean, p_msg text) RETURNS void LANGUAGE plpgsql AS $$
BEGIN IF p_ok IS NOT TRUE THEN RAISE EXCEPTION 'ASSERTION FAILED: %', p_msg; END IF; END;
$$;

-- @@ Test 1: 11,019,900 remitted over several days of a month x 100 / 22,000,000 = 50.09% -> band 50
DO $$
DECLARE r record; f uuid := 'f9d20000-0000-0000-0000-000000000001';
  a uuid := 'c9d20000-0000-0000-0000-000000000001'; b uuid := 'c9d20000-0000-0000-0000-000000000002';
BEGIN
  PERFORM public.set_marketer_commission_rate(a, 5);
  PERFORM public.set_marketer_commission_rate(b, 2);
  INSERT INTO rep_remittances(factory_id, sales_rep_id, amount, remittance_date, remittance_number) VALUES
    (f, a, 6000000, '2026-12-01', 'RM-MP-1'), (f, a, 5019900, '2026-12-15', 'RM-MP-2'),
    (f, b, 7700000, '2026-12-02', 'RM-MP-3'),
    (f, a, 999, '2027-01-02', 'RM-MP-4');
  SELECT * INTO r FROM public.marketer_period_commission(f, '2026-12-01', '2026-12-31') WHERE sales_rep_id = a;
  PERFORM pg_temp.check(r.target = 22000000 AND r.remitted = 11019900 AND r.achievement = 50.09
                        AND r.band = 50 AND r.tier = 'A' AND r.commission = 100000, 'Alpha: ' || row_to_json(r)::text);
  -- The amount remitted gives the status (20261207100000). Status B: 7,700,000 / 11,000,000 = 70% -> band 70 -> 100,000 x 70% = 70,000
  SELECT * INTO r FROM public.marketer_period_commission(f, '2026-12-01', '2026-12-31') WHERE sales_rep_id = b;
  PERFORM pg_temp.check(r.target = 11000000 AND r.achievement = 70 AND r.band = 70 AND r.commission = 70000,
                        'Beta: ' || row_to_json(r)::text);
  -- Every active marketer is listed, even with nothing.
  PERFORM pg_temp.check((SELECT count(*) FROM public.marketer_period_commission(f, '2026-12-01', '2026-12-31')) = 3,
                        'all three marketers listed');
  -- Two months -> one row per marketer per month.
  PERFORM pg_temp.check((SELECT count(*) FROM public.marketer_period_commission(f, '2026-12-01', '2027-01-31')) = 6,
                        'one row per month');
END $$;
