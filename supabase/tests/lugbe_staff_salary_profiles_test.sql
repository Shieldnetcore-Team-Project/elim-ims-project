-- ============================================================================
-- Acceptance tests: lugbe_staff_salary_profiles (20261204110000)
-- ============================================================================

CREATE OR REPLACE FUNCTION pg_temp.check(p_ok boolean, p_msg text) RETURNS void LANGUAGE plpgsql AS $$
BEGIN IF p_ok IS NOT TRUE THEN RAISE EXCEPTION 'ASSERTION FAILED: %', p_msg; END IF; END;
$$;

-- @@ Test 1: 59 Lugbe staff whose net pay matches the sheet
DO $$
DECLARE
  v_l uuid := (SELECT id FROM factories WHERE code = 'lugbe');
  net numeric;
BEGIN
  PERFORM pg_temp.check((SELECT count(*) FROM employees WHERE factory_id = v_l) = 59, 'fifty-nine staff');
  -- Net = gross - PAYE - savings; sheet grand total 5,917,059.01 + Kor Christopher
  -- (blank on the sheet; 110,000 - 1,000 - 5,000 = 104,000).
  SELECT sum(basic_salary + housing_allowance + transport_allowance + hazard_allowance + medical_allowance
             + additional_savings - paye_monthly - savings_deduction) INTO net
    FROM employees WHERE factory_id = v_l;
  PERFORM pg_temp.check(net = 5917059.01 + 104000, 'net total ' || net);
  PERFORM pg_temp.check((SELECT basic_salary + housing_allowance + transport_allowance + hazard_allowance + medical_allowance
                                - paye_monthly - savings_deduction
                           FROM employees WHERE factory_id = v_l AND full_name = 'Joel Gershon') = 171575, 'Joel 171,575');
  PERFORM pg_temp.check((SELECT account_name FROM employees WHERE factory_id = v_l AND full_name = 'Chukwurah Blessing')
                        = 'Chalbyen Oliver', 'account name from brackets');
  PERFORM pg_temp.check((SELECT bank_name FROM employees WHERE factory_id = v_l AND full_name = 'Sesan Adeyele') = 'ZENITH', 'bank');
  PERFORM pg_temp.check((SELECT department FROM employees WHERE factory_id = v_l AND full_name = 'Kwa Esther') = 'Cleaners', 'section');
  PERFORM pg_temp.check(NOT EXISTS (SELECT 1 FROM employees e JOIN factories f ON f.id = e.factory_id
                                     WHERE f.code = 'water' AND e.full_name = 'Joel Gershon'), 'Kubwa untouched');
END $$;

-- @@ Test 2: payroll adds hazard / add. savings and takes PAYE + savings from the profile
DO $$
DECLARE
  v_l uuid := (SELECT id FROM factories WHERE code = 'lugbe');
  v_e uuid := (SELECT id FROM employees WHERE factory_id = (SELECT id FROM factories WHERE code = 'lugbe')
                 AND full_name = 'Chalbyen Oliver Banda');
  v_j uuid := (SELECT id FROM employees WHERE factory_id = (SELECT id FROM factories WHERE code = 'lugbe')
                 AND full_name = 'Joel Gershon');
  r jsonb;
BEGIN
  INSERT INTO auth.users(id, email) VALUES ('a4200000-0000-0000-0000-000000000001', 'admin@lsp');
  INSERT INTO user_roles(user_id, role) VALUES ('a4200000-0000-0000-0000-000000000001', 'super_admin') ON CONFLICT DO NOTHING;
  PERFORM set_config('test.uid', 'a4200000-0000-0000-0000-000000000001', true);

  r := public.process_payroll(jsonb_build_object('factory_id', v_l, 'employee_id', v_e,
                                                 'period_month', 11, 'period_year', 2026));
  PERFORM pg_temp.check((r->>'gross_salary')::numeric = 180000 AND (r->>'net_salary')::numeric = 180000, 'Chalbyen: ' || r::text);
  r := public.process_payroll(jsonb_build_object('factory_id', v_l, 'employee_id', v_j,
                                                 'period_month', 11, 'period_year', 2026));
  PERFORM pg_temp.check((r->>'gross_salary')::numeric = 240000 AND (r->>'net_salary')::numeric = 171575, 'Joel: ' || r::text);
  PERFORM pg_temp.check((SELECT savings FROM payroll WHERE employee_id = v_j) = 60000, 'savings kept on the run');
END $$;
