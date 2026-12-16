-- ============================================================================
-- Acceptance tests: 20261216110000_correct_payment_amount.sql
-- 55,000 recorded for 5,500, in every state the account can be in by then.
-- ============================================================================
INSERT INTO auth.users(id, email) VALUES
  ('af500000-0000-0000-0000-0000000000a1', 'acct@cpa'), ('af500000-0000-0000-0000-0000000000a2', 'store@cpa'),
  ('af500000-0000-0000-0000-0000000000a3', 'admin@cpa');
DELETE FROM user_roles WHERE user_id::text LIKE 'af500000%';
INSERT INTO user_roles(user_id, role, factory_id)
SELECT v.u::uuid, v.r, f.id FROM factories f,
  (VALUES ('af500000-0000-0000-0000-0000000000a1', 'accountant'), ('af500000-0000-0000-0000-0000000000a2', 'production')) v(u, r)
 WHERE f.code = 'lugbe';
INSERT INTO user_roles(user_id, role, factory_id) VALUES ('af500000-0000-0000-0000-0000000000a3', 'super_admin', NULL);
INSERT INTO products(id, factory_id, name, unit, unit_price, current_stock, product_type)
SELECT 'df500000-0000-0000-0000-000000000001', id, 'CPA 50cl', 'Pack', 100, 1000000, 'finished' FROM factories WHERE code = 'lugbe';
INSERT INTO sales_reps(id, factory_id, code, full_name, kind)
SELECT 'bf500000-0000-0000-0000-000000000001', id, 'CPA-M', 'CPA Marketer', 'rep' FROM factories WHERE code = 'lugbe';
INSERT INTO rep_stock(sales_rep_id, product_id, factory_id, quantity)
SELECT 'bf500000-0000-0000-0000-000000000001', 'df500000-0000-0000-0000-000000000001', id, 10000 FROM factories WHERE code = 'lugbe';
INSERT INTO customers(id, factory_id, name, registered, sales_rep_id)
SELECT ('cf500000-0000-0000-0000-00000000000' || n)::uuid, f.id, 'CPA Distributor ' || n, true,
       CASE WHEN n = 8 THEN 'bf500000-0000-0000-0000-000000000001'::uuid END
  FROM factories f, generate_series(1, 9) n WHERE f.code = 'lugbe';

CREATE OR REPLACE FUNCTION pg_temp.who(n int) RETURNS void LANGUAGE sql AS
$$ SELECT set_config('test.uid', 'af500000-0000-0000-0000-0000000000a' || n, false) $$;
CREATE OR REPLACE FUNCTION pg_temp.check(p_ok boolean, p_msg text) RETURNS void LANGUAGE plpgsql AS $$
BEGIN IF p_ok IS NOT TRUE THEN RAISE EXCEPTION 'ASSERTION FAILED: %', p_msg; END IF; END; $$;
CREATE OR REPLACE FUNCTION pg_temp.err(p_sql text) RETURNS text LANGUAGE plpgsql AS $$
BEGIN EXECUTE p_sql; RETURN NULL; EXCEPTION WHEN OTHERS THEN RETURN SQLERRM; END; $$;
CREATE OR REPLACE FUNCTION pg_temp.f() RETURNS uuid LANGUAGE sql AS $$ SELECT id FROM factories WHERE code = 'lugbe' $$;
CREATE OR REPLACE FUNCTION pg_temp.c(n int) RETURNS uuid LANGUAGE sql AS $$ SELECT ('cf500000-0000-0000-0000-00000000000' || n)::uuid $$;
CREATE OR REPLACE FUNCTION pg_temp.pay(n int, a numeric, s uuid DEFAULT NULL) RETURNS uuid LANGUAGE sql AS
$$ SELECT (public.record_payment(jsonb_build_object('factory_id', pg_temp.f(), 'customer_id', pg_temp.c(n), 'amount', a,
     'payment_method', 'pos', 'sale_id', s, 'idempotency_key', 'cpa-' || n || '-' || a || '-' || random()))->>'payment_id')::uuid $$;
CREATE OR REPLACE FUNCTION pg_temp.sell(n int, v numeric) RETURNS uuid LANGUAGE plpgsql AS $$
DECLARE r jsonb; BEGIN
  PERFORM pg_temp.who(3);
  r := public.create_sale(jsonb_build_object('factory_id', pg_temp.f(), 'customer_id', pg_temp.c(n), 'customer_name', 'CPA',
         'items', jsonb_build_array(jsonb_build_object('product_id', 'df500000-0000-0000-0000-000000000001', 'quantity', v / 100, 'unit_price', 100))));
  UPDATE sales SET created_at = clock_timestamp() WHERE id = (r->>'sale_id')::uuid;
  UPDATE debts SET created_at = clock_timestamp() WHERE sale_id = (r->>'sale_id')::uuid;
  PERFORM pg_temp.who(1);
  RETURN (r->>'sale_id')::uuid; END; $$;
-- Customer, debts, ledger and statement all say the same; invoices add up.
CREATE OR REPLACE FUNCTION pg_temp.is(n int, adv numeric, owed numeric, msg text) RETURNS void LANGUAGE plpgsql AS $$
DECLARE r record; l record; d record; BEGIN
  SELECT credit_balance a, outstanding_balance o, (SELECT COALESCE(SUM(outstanding), 0) FROM debts WHERE customer_id = pg_temp.c(n)) d
    INTO r FROM customers WHERE id = pg_temp.c(n);
  SELECT credit_after a, debt_after o INTO l FROM customer_account_transactions WHERE customer_id = pg_temp.c(n) ORDER BY seq DESC LIMIT 1;
  SELECT credit_after a, debt_after o INTO d FROM public._customer_ledger_by_date(pg_temp.c(n)) ORDER BY seq DESC LIMIT 1;
  PERFORM pg_temp.check(r.a = adv AND r.o = owed AND r.d = owed, msg || ' account: ' || r::text);
  PERFORM pg_temp.check(COALESCE(l.a, 0) = adv AND COALESCE(l.o, 0) = owed, msg || ' ledger: ' || l::text);
  PERFORM pg_temp.check(COALESCE(d.a, 0) = adv AND COALESCE(d.o, 0) = owed, msg || ' statement: ' || d::text);
  PERFORM pg_temp.check(NOT EXISTS (SELECT 1 FROM sales s WHERE s.customer_id = pg_temp.c(n) AND s.deleted_at IS NULL AND s.status = 'posted'
      AND (GREATEST(s.grand_total - s.amount_paid - s.credit_applied, 0) <> s.balance
           OR s.balance <> COALESCE((SELECT SUM(outstanding) FROM debts WHERE sale_id = s.id), 0))), msg || ': invoices add up');
END; $$;

-- @@ Test 1: 55,000 for 5,500 -- the invoice owes again, a discount is possible again, one clean line on the statement
DO $$
DECLARE s uuid; p uuid; r jsonb; i uuid;
BEGIN
  s := pg_temp.sell(1, 40000);
  p := pg_temp.pay(1, 55000);
  PERFORM pg_temp.is(1, 15000, 0, 'as entered');
  i := (SELECT id FROM sale_items WHERE sale_id = s);
  PERFORM pg_temp.check(pg_temp.err(format('SELECT public.adjust_sale_lines(%L, %L)', s,
    jsonb_build_array(jsonb_build_object('item_id', i, 'discount', 5)))) LIKE '%more than the balance%', 'no discount while overpaid');
  r := public.correct_payment(p, 5500, NULL, NULL, 'one zero too many');
  PERFORM pg_temp.check((r->>'owed')::numeric = 34500 AND (r->>'advance')::numeric = 0, r::text);
  PERFORM pg_temp.is(1, 0, 34500, 'corrected');
  PERFORM pg_temp.check((SELECT amount = 5500 AND status = 'confirmed' FROM payments_received WHERE id = p), 'receipt');
  PERFORM pg_temp.check((SELECT SUM(amount) FROM debt_payments WHERE debt_id IN (SELECT id FROM debts WHERE sale_id = s)) = 5500, 'debt payments');
  PERFORM pg_temp.check((SELECT COUNT(*) = 1 AND SUM(cash_paid) = 5500 FROM customer_account_transactions WHERE payment_id = p), 'one line');
  PERFORM public.adjust_sale_lines(s, jsonb_build_array(jsonb_build_object('item_id', i, 'discount', 5)));
  PERFORM pg_temp.is(1, 0, 32500, 'discount given');
  PERFORM pg_temp.check(EXISTS (SELECT 1 FROM audit_logs WHERE action = 'payment_corrected' AND entity_id = p::text
                                 AND (old_value->>'amount')::numeric = 55000), 'audit');
END $$;

-- @@ Test 2: too little -- 5,500 for 55,000: pays what is owed, the rest is advance
DO $$
DECLARE p uuid;
BEGIN
  PERFORM pg_temp.sell(2, 40000);
  p := pg_temp.pay(2, 5500);
  PERFORM public.correct_payment(p, 55000, 'transfer');
  PERFORM pg_temp.is(2, 15000, 0, 'raised');
  PERFORM pg_temp.check((SELECT payment_method = 'transfer' FROM payments_received WHERE id = p), 'method too');
  PERFORM public.correct_payment(p, 5500);
  PERFORM pg_temp.is(2, 0, 34500, 'and back');
END $$;

-- @@ Test 3: the extra was already used on a later supply -- that supply owes again
DO $$
DECLARE p uuid; s uuid;
BEGIN
  PERFORM pg_temp.sell(3, 10000);
  p := pg_temp.pay(3, 55000);
  s := pg_temp.sell(3, 30000);
  PERFORM pg_temp.is(3, 15000, 0, 'used');
  PERFORM public.correct_payment(p, 5500);
  PERFORM pg_temp.is(3, 0, 34500, 'taken back');
  PERFORM pg_temp.check((SELECT credit_applied = 0 AND balance = 30000 FROM sales WHERE id = s), 'later supply');
  -- and raised again
  PERFORM public.correct_payment(p, 50000);
  PERFORM pg_temp.is(3, 10000, 0, 'raised again');
END $$;

-- @@ Test 4: entered twice -- one is taken out; it stays on the list as reversed
DO $$
DECLARE p uuid;
BEGIN
  PERFORM pg_temp.sell(4, 20000);
  PERFORM pg_temp.pay(4, 20000);
  p := pg_temp.pay(4, 20000);
  PERFORM public.correct_payment(p, 0, NULL, NULL, 'entered twice');
  PERFORM pg_temp.is(4, 0, 0, 'removed');
  PERFORM pg_temp.check((SELECT status = 'reversed' AND amount = 20000 FROM payments_received WHERE id = p), 'reversed');
  PERFORM pg_temp.check(pg_temp.err(format('SELECT public.correct_payment(%L, 5)', p)) LIKE '%already reversed%', 'once');
END $$;

-- @@ Test 5: several invoices and a pay-on-invoice payment -- the last one paid owes first
DO $$
DECLARE a uuid; b uuid; p uuid;
BEGIN
  a := pg_temp.sell(5, 10000);
  b := pg_temp.sell(5, 10000);
  p := pg_temp.pay(5, 18000, b);
  PERFORM pg_temp.check((SELECT balance FROM sales WHERE id = a) = 2000, 'b first, then a');
  PERFORM public.correct_payment(p, 9000);
  PERFORM pg_temp.is(5, 0, 11000, 'two invoices');
  PERFORM pg_temp.check((SELECT balance FROM sales WHERE id = b) = 1000, 'stays on b');
END $$;

-- @@ Test 6: goods returned after the payment
DO $$
DECLARE p uuid;
BEGIN
  PERFORM pg_temp.sell(6, 10000);
  p := pg_temp.pay(6, 10000);
  UPDATE factories SET code = 'lugbe_x' WHERE code = 'lugbe';   -- keep the credit, as Kubwa does
  PERFORM public._warehouse_customer_return_core(jsonb_build_object('customer_id', pg_temp.c(6), 'all_products', true,
    'return_date', public._lagos_today(), 'items', jsonb_build_array(jsonb_build_object('product_id', 'df500000-0000-0000-0000-000000000001', 'quantity', 40))))
    FROM (SELECT pg_temp.who(3)) x;
  UPDATE factories SET code = 'lugbe' WHERE code = 'lugbe_x';
  PERFORM pg_temp.who(1);
  PERFORM pg_temp.is(6, 4000, 0, 'returned');
  PERFORM public.correct_payment(p, 1000);
  PERFORM pg_temp.is(6, 0, 5000, 'bought 6,000, paid 1,000');
END $$;

-- @@ Test 6b: the same in Lugbe, where the return was cleared off the account
DO $$
DECLARE p uuid;
BEGIN
  PERFORM pg_temp.sell(9, 10000);
  p := pg_temp.pay(9, 10000);
  PERFORM pg_temp.who(3);
  PERFORM public.warehouse_receive_customer_return(jsonb_build_object('customer_id', pg_temp.c(9), 'all_products', true,
    'items', jsonb_build_array(jsonb_build_object('product_id', 'df500000-0000-0000-0000-000000000001', 'quantity', 40))));
  PERFORM pg_temp.who(1);
  PERFORM pg_temp.is(9, 0, 0, 'returned and cleared');
  PERFORM public.correct_payment(p, 1000);
  PERFORM pg_temp.is(9, 0, 5000, 'bought 6,000, paid 1,000');
END $$;

-- @@ Test 7: date only
DO $$
DECLARE p uuid;
BEGIN
  PERFORM pg_temp.sell(7, 10000);
  p := pg_temp.pay(7, 4000);
  PERFORM public.correct_payment(p, 4000, NULL, public._lagos_today() - 1);
  PERFORM pg_temp.is(7, 0, 6000, 'same money');
  PERFORM pg_temp.check((SELECT payment_date FROM payments_received WHERE id = p) = public._lagos_today() - 1
    AND (SELECT payment_date FROM debt_payments ORDER BY created_at DESC LIMIT 1) = public._lagos_today() - 1, 'date');
  PERFORM pg_temp.check(pg_temp.err(format('SELECT public.correct_payment(%L, 4000)', p)) LIKE 'Nothing was changed%', 'no change');
  PERFORM pg_temp.check(pg_temp.err(format('SELECT public.correct_payment(%L, 4000, NULL, %L)', p, public._lagos_today() + 1)) LIKE '%future%', 'future');
  PERFORM pg_temp.who(2);
  PERFORM pg_temp.check(pg_temp.err(format('SELECT public.correct_payment(%L, 5)', p)) LIKE '%Insufficient%', 'rights');
  PERFORM pg_temp.who(1);
END $$;

-- @@ Test 8: a marketer's customer paid with the sale itself -- down, up past the total, out
DO $$
DECLARE s uuid; p uuid;
BEGIN
  s := (public.record_marketer_customer_sale(jsonb_build_object('sales_rep_id', 'bf500000-0000-0000-0000-000000000001',
         'customer_id', pg_temp.c(8), 'items', jsonb_build_array(jsonb_build_object('product_id', 'df500000-0000-0000-0000-000000000001',
         'quantity', 600, 'unit_price', 100)), 'payment', jsonb_build_object('amount', 60000, 'method', 'cash')))->>'sale_id')::uuid;
  p := (SELECT id FROM payments_received WHERE sale_id = s);
  PERFORM pg_temp.check((SELECT at_point_of_sale FROM payments_received WHERE id = p), 'with the sale');
  PERFORM public.correct_payment(p, 6000);
  PERFORM pg_temp.is(8, 0, 54000, 'down');
  PERFORM pg_temp.check((SELECT sales_rep_id = 'bf500000-0000-0000-0000-000000000001' FROM debts WHERE sale_id = s), 'on the marketer');
  PERFORM public.correct_payment(p, 20000);
  PERFORM pg_temp.is(8, 0, 40000, 'up');
  PERFORM public.correct_payment(p, 65000);
  PERFORM pg_temp.is(8, 5000, 0, 'past the total');
  PERFORM public.correct_payment(p, 0);
  PERFORM pg_temp.is(8, 0, 60000, 'out');
END $$;

-- @@ Test 9: a marketer's remittance -- corrected, then removed
DO $$
DECLARE r uuid;
BEGIN
  r := (public.record_rep_remittance(jsonb_build_object('factory_id', pg_temp.f(), 'sales_rep_id', 'bf500000-0000-0000-0000-000000000001',
        'amount', 55000, 'payment_method', 'cash'))->>'id')::uuid;
  PERFORM public.correct_rep_remittance(r, 5500, 'pos', NULL, 'typo');
  PERFORM pg_temp.check((SELECT amount = 5500 AND payment_method = 'pos' FROM rep_remittances WHERE id = r), 'corrected');
  PERFORM pg_temp.check((public.rep_sales_account('bf500000-0000-0000-0000-000000000001')->>'cash_remitted')::numeric = 5500, 'account');
  PERFORM pg_temp.who(2);
  PERFORM pg_temp.check(pg_temp.err(format('SELECT public.correct_rep_remittance(%L, 5)', r)) LIKE '%Insufficient%', 'rights');
  PERFORM pg_temp.who(1);
  PERFORM public.correct_rep_remittance(r, 0);
  PERFORM pg_temp.check(NOT EXISTS (SELECT 1 FROM rep_remittances WHERE id = r)
    AND EXISTS (SELECT 1 FROM audit_logs WHERE action = 'remittance_removed' AND entity_id = r::text), 'removed, on the trail');
END $$;

-- @@ Test 10: a walk-in's payment; the ledger is still append-only otherwise
DO $$
DECLARE p uuid := gen_random_uuid(); s uuid := gen_random_uuid(); d uuid := gen_random_uuid();
BEGIN
  INSERT INTO sales(id, factory_id, invoice_number, sale_date, customer_name, subtotal, grand_total, amount_paid, balance, status, payment_method)
  VALUES (s, pg_temp.f(), 'CPA-W', CURRENT_DATE, 'Walk In', 9000, 9000, 0, 9000, 'posted', 'cash');
  INSERT INTO debts(id, factory_id, sale_id, total_amount, amount_paid, outstanding, status) VALUES (d, pg_temp.f(), s, 9000, 0, 9000, 'unpaid');
  p := (public.record_payment(jsonb_build_object('factory_id', pg_temp.f(), 'debt_id', d, 'amount', 5000, 'payment_method', 'cash'))->>'payment_id')::uuid;
  PERFORM public.correct_payment(p, 500);
  PERFORM pg_temp.check((SELECT amount_paid = 500 AND balance = 8500 FROM sales WHERE id = s)
    AND (SELECT outstanding = 8500 AND amount_paid = 500 FROM debts WHERE id = d)
    AND (SELECT amount = 500 FROM debt_payments WHERE debt_id = d), 'walk-in');
  PERFORM pg_temp.check(pg_temp.err(format('SELECT public.correct_payment(%L, 9999)', p)) LIKE '%more than%', 'not past the invoice');
  PERFORM pg_temp.check(pg_temp.err('DELETE FROM customer_account_transactions') LIKE '%append-only%', 'append-only');
END $$;
