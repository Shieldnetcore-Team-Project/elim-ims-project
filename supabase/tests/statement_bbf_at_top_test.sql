-- Acceptance test: 20261211100000 -- a balance brought forward stands at the top of the statement.
INSERT INTO factories(id, code, name) VALUES ('f9eb0000-0000-0000-0000-000000000001', 'bbftop', 'BBF Factory');
INSERT INTO auth.users(id, email) VALUES ('a9eb0000-0000-0000-0000-000000000001', 'admin@bbftop');
INSERT INTO user_roles(user_id, role) VALUES ('a9eb0000-0000-0000-0000-000000000001', 'super_admin') ON CONFLICT DO NOTHING;
INSERT INTO customers(id, factory_id, name, registered) VALUES
  ('b9eb0000-0000-0000-0000-000000000001', 'f9eb0000-0000-0000-0000-000000000001', 'BBF Customer', true),
  ('b9eb0000-0000-0000-0000-000000000002', 'f9eb0000-0000-0000-0000-000000000001', 'BBF Late', true);
SELECT set_config('test.uid', 'a9eb0000-0000-0000-0000-000000000001', false);

CREATE OR REPLACE FUNCTION pg_temp.check(p_ok boolean, p_msg text) RETURNS void LANGUAGE plpgsql AS $$
BEGIN IF p_ok IS NOT TRUE THEN RAISE EXCEPTION 'ASSERTION FAILED: %', p_msg; END IF; END;
$$;

-- @@ Test 1: owed as at 28 Oct, loaded after November's entries -> top, and brought forward into November
DO $$
DECLARE f uuid := 'f9eb0000-0000-0000-0000-000000000001'; c uuid := 'b9eb0000-0000-0000-0000-000000000001';
  d uuid; s jsonb; l jsonb;
BEGIN
  INSERT INTO customer_account_transactions(factory_id, customer_id, txn_type, amount, debt_delta, credit_after, debt_after, created_at)
  VALUES (f, c, 'DEBIT_ADJUSTMENT', 240000, 240000, 0, 240000, '2026-11-05 10:00+01');
  INSERT INTO debts(factory_id, customer_id, total_amount, outstanding, amount_paid, status, created_at)
  VALUES (f, c, 1747550, 1747550, 0, 'unpaid', '2026-10-28 12:00+01') RETURNING id INTO d;
  INSERT INTO customer_account_transactions(factory_id, customer_id, txn_type, amount, debt_delta, credit_after, debt_after, debt_id, created_at)
  VALUES (f, c, 'OPENING_BALANCE', 1747550, 1747550, 0, 1987550, d, '2026-12-04 10:00+01');

  l := public.customer_statement(c, NULL, NULL)->'lines';
  PERFORM pg_temp.check(l->0->>'type' = 'OPENING_BALANCE' AND (l->0->>'date')::date = DATE '2026-10-28'
    AND (l->0->>'debt_after')::numeric = 1747550 AND (l->1->>'debt_after')::numeric = 1987550, l::text);

  s := public.customer_statement(c, DATE '2026-11-01', NULL);
  PERFORM pg_temp.check((s->'opening'->>'debt')::numeric = 1747550 AND jsonb_array_length(s->'lines') = 1
    AND (s->'closing'->>'debt')::numeric = 1987550, s::text);
END $$;

-- @@ Test 2: a balance whose as-of date is after the first entry still stands first
DO $$
DECLARE f uuid := 'f9eb0000-0000-0000-0000-000000000001'; c uuid := 'b9eb0000-0000-0000-0000-000000000002';
  d uuid; l jsonb;
BEGIN
  INSERT INTO customer_account_transactions(factory_id, customer_id, txn_type, amount, debt_delta, credit_after, debt_after, created_at)
  VALUES (f, c, 'DEBIT_ADJUSTMENT', 100, 100, 0, 100, '2026-11-05 10:00+01');
  INSERT INTO debts(factory_id, customer_id, total_amount, outstanding, amount_paid, status, created_at)
  VALUES (f, c, 500, 500, 0, 'unpaid', '2026-11-30 12:00+01') RETURNING id INTO d;
  INSERT INTO customer_account_transactions(factory_id, customer_id, txn_type, amount, debt_delta, credit_after, debt_after, debt_id, created_at)
  VALUES (f, c, 'OPENING_BALANCE', 500, 500, 0, 600, d, '2026-12-04 10:00+01');
  l := public.customer_statement(c, NULL, NULL)->'lines';
  PERFORM pg_temp.check(l->0->>'type' = 'OPENING_BALANCE' AND (l->0->>'date')::date = DATE '2026-11-05'
    AND (l->0->>'debt_after')::numeric = 500 AND (l->1->>'debt_after')::numeric = 600, l::text);
END $$;
