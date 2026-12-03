-- Acceptance test: 20261203160000 -- Lugbe accountant expenses post at once; Kubwa's still wait.
INSERT INTO auth.users(id, email) VALUES ('a9d30000-0000-0000-0000-000000000009', 'admin@lx');
INSERT INTO user_roles(user_id, role) VALUES ('a9d30000-0000-0000-0000-000000000009', 'super_admin') ON CONFLICT DO NOTHING;
INSERT INTO auth.users(id, email) VALUES ('a9d30000-0000-0000-0000-000000000001', 'acct@lx');
DELETE FROM user_roles WHERE user_id = 'a9d30000-0000-0000-0000-000000000001';
INSERT INTO user_roles(user_id, role) VALUES ('a9d30000-0000-0000-0000-000000000001', 'accountant');
SELECT set_config('test.uid', 'a9d30000-0000-0000-0000-000000000001', false);

CREATE OR REPLACE FUNCTION pg_temp.check(p_ok boolean, p_msg text) RETURNS void LANGUAGE plpgsql AS $$
BEGIN IF p_ok IS NOT TRUE THEN RAISE EXCEPTION 'ASSERTION FAILED: %', p_msg; END IF; END;
$$;

-- @@ Test 1: accountant's Lugbe expense is posted, Kubwa expense stays pending
DO $$
DECLARE u uuid := 'a9d30000-0000-0000-0000-000000000001'; l uuid; k uuid; s1 text; s2 text;
BEGIN
  INSERT INTO expenses(factory_id, expense_date, description, amount, payment_method, recorded_by, submitted_by)
  VALUES ((SELECT id FROM factories WHERE code = 'lugbe'), CURRENT_DATE, 'Incentive for Security', 10000, 'cash', u, u)
  RETURNING status::text INTO s1;
  INSERT INTO expenses(factory_id, expense_date, description, amount, payment_method, recorded_by, submitted_by)
  VALUES ((SELECT id FROM factories WHERE code = 'water'), CURRENT_DATE, 'Kubwa expense', 5000, 'cash', u, u)
  RETURNING status::text INTO s2;
  PERFORM pg_temp.check(s1 = 'posted', 'Lugbe posted: ' || s1);
  PERFORM pg_temp.check(s2 = 'pending_approval', 'Kubwa pending: ' || s2);
END $$;
