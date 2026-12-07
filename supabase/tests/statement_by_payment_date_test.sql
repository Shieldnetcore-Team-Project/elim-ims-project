-- Acceptance test: 20261207130000 -- a back-dated payment stands on its payment date.
INSERT INTO factories(id, code, name) VALUES ('f9ea0000-0000-0000-0000-000000000001', 'sbpfac', 'SBP Factory');
INSERT INTO auth.users(id, email) VALUES ('a9ea0000-0000-0000-0000-000000000001', 'admin@sbp');
INSERT INTO user_roles(user_id, role) VALUES ('a9ea0000-0000-0000-0000-000000000001', 'super_admin') ON CONFLICT DO NOTHING;
INSERT INTO customers(id, factory_id, name, registered) VALUES ('b9ea0000-0000-0000-0000-000000000001', 'f9ea0000-0000-0000-0000-000000000001', 'SBP Customer', true);
SELECT set_config('test.uid', 'a9ea0000-0000-0000-0000-000000000001', false);

CREATE OR REPLACE FUNCTION pg_temp.check(p_ok boolean, p_msg text) RETURNS void LANGUAGE plpgsql AS $$
BEGIN IF p_ok IS NOT TRUE THEN RAISE EXCEPTION 'ASSERTION FAILED: %', p_msg; END IF; END;
$$;

-- @@ Test 1: 1,500 owed since 10 days ago, 600 paid 5 days ago but entered today
DO $$
DECLARE f uuid := 'f9ea0000-0000-0000-0000-000000000001'; c uuid := 'b9ea0000-0000-0000-0000-000000000001';
  t date := (now() AT TIME ZONE 'Africa/Lagos')::date; s jsonb; l jsonb;
BEGIN
  UPDATE customers SET outstanding_balance = 1500 WHERE id = c;
  INSERT INTO debts(factory_id, customer_id, total_amount, outstanding, amount_paid, status) VALUES (f, c, 1500, 1500, 0, 'unpaid');
  INSERT INTO customer_account_transactions(factory_id, customer_id, txn_type, amount, debt_delta, credit_after, debt_after, created_at)
  VALUES (f, c, 'OPENING_BALANCE', 1000, 1000, 0, 1000, now() - interval '10 days'),
         (f, c, 'DEBIT_ADJUSTMENT', 500, 500, 0, 1500, now() - interval '2 days');
  PERFORM public.record_payment(jsonb_build_object('factory_id', f, 'customer_id', c, 'amount', 600,
                                                   'payment_method', 'cash', 'payment_date', t - 5));
  s := public.customer_statement(c, NULL, NULL);
  l := s->'lines';
  PERFORM pg_temp.check(jsonb_array_length(l) = 3 AND l->1->>'type' = 'DEBT_SETTLEMENT'
    AND (l->1->>'date')::date = t - 5 AND (l->1->>'debt_after')::numeric = 400
    AND (l->2->>'debt_after')::numeric = 900, l::text);
  PERFORM pg_temp.check((s->'closing'->>'debt')::numeric = 900
    AND (SELECT outstanding_balance FROM customers WHERE id = c) = 900, 'closing = the account');
  -- A statement for the day it was paid has it; one for today does not, and opens at the right balance.
  s := public.customer_statement(c, t - 5, t - 5);
  PERFORM pg_temp.check(jsonb_array_length(s->'lines') = 1 AND (s->'opening'->>'debt')::numeric = 1000
    AND (s->'closing'->>'debt')::numeric = 400, s::text);
  s := public.customer_statement(c, t, t);
  PERFORM pg_temp.check(jsonb_array_length(s->'lines') = 0 AND (s->'opening'->>'debt')::numeric = 900, s::text);
END $$;

-- @@ Test 2: reversing it puts the reversal on today and keeps the payment on its day
DO $$
DECLARE c uuid := 'b9ea0000-0000-0000-0000-000000000001'; t date := (now() AT TIME ZONE 'Africa/Lagos')::date; l jsonb;
BEGIN
  PERFORM public.reverse_payment((SELECT id FROM payments_received WHERE customer_id = c), 'test');
  l := public.customer_statement(c, NULL, NULL)->'lines';
  PERFORM pg_temp.check((l->1->>'date')::date = t - 5 AND (l->3->>'date')::date = t
    AND (l->3->>'debt_after')::numeric = 1500, l::text);
END $$;
