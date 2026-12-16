-- ============================================================================
-- Acceptance tests: 20261216100000_advance_comes_back_and_is_used.sql
-- IKP Store's account: 4,575,000 + 765,000 paid; 2,025,000 on the first
-- supply, then supplies from the advance, one of them returned.
-- ============================================================================
INSERT INTO auth.users(id, email) VALUES ('ae300000-0000-0000-0000-000000000001', 'admin@adv3');
INSERT INTO user_roles(user_id, role, factory_id) VALUES
  ('ae300000-0000-0000-0000-000000000001', 'super_admin', NULL) ON CONFLICT DO NOTHING;
INSERT INTO products(id, factory_id, name, unit, unit_price, current_stock, product_type)
SELECT ('de300000-0000-0000-0000-00000000000' || CASE code WHEN 'lugbe' THEN 1 ELSE 2 END)::uuid,
       id, 'ADV3 50cl', 'Pack', 2550, 100000, 'finished' FROM factories WHERE code IN ('lugbe', 'water');
INSERT INTO customers(id, factory_id, name, registered)
SELECT ('ce300000-0000-0000-0000-00000000000' || CASE code WHEN 'lugbe' THEN 1 ELSE 2 END)::uuid,
       id, 'ADV3 Store ' || code, true FROM factories WHERE code IN ('lugbe', 'water');
SELECT set_config('test.uid', 'ae300000-0000-0000-0000-000000000001', false);

CREATE TEMP TABLE _advance_fix(customer_id uuid PRIMARY KEY, factory text, customer text, given_back numeric DEFAULT 0,
  taken_off_owed numeric DEFAULT 0, advance_now numeric, owes_now numeric);
CREATE OR REPLACE FUNCTION pg_temp.check(p_ok boolean, p_msg text) RETURNS void LANGUAGE plpgsql AS $$
BEGIN IF p_ok IS NOT TRUE THEN RAISE EXCEPTION 'ASSERTION FAILED: %', p_msg; END IF; END; $$;
-- n: 1 lugbe, 2 kubwa
CREATE OR REPLACE FUNCTION pg_temp.f(n int) RETURNS uuid LANGUAGE sql AS
$$ SELECT id FROM factories WHERE code = CASE n WHEN 1 THEN 'lugbe' ELSE 'water' END $$;
CREATE OR REPLACE FUNCTION pg_temp.c(n int) RETURNS uuid LANGUAGE sql AS $$ SELECT ('ce300000-0000-0000-0000-00000000000' || n)::uuid $$;
CREATE OR REPLACE FUNCTION pg_temp.pay(n int, a numeric) RETURNS jsonb LANGUAGE sql AS
$$ SELECT public.record_payment(jsonb_build_object('factory_id', pg_temp.f(n), 'customer_id', pg_temp.c(n), 'amount', a, 'payment_method', 'pos')) $$;
CREATE OR REPLACE FUNCTION pg_temp.sell(n int, q numeric, p numeric) RETURNS uuid LANGUAGE plpgsql AS $$
DECLARE v jsonb; BEGIN
  v := public.create_sale(jsonb_build_object('factory_id', pg_temp.f(n), 'customer_id', pg_temp.c(n), 'customer_name', 'ADV3',
         'items', jsonb_build_array(jsonb_build_object('product_id', 'de300000-0000-0000-0000-00000000000' || n, 'quantity', q, 'unit_price', p))));
  UPDATE sales SET created_at = clock_timestamp() WHERE id = (v->>'sale_id')::uuid;
  RETURN (v->>'sale_id')::uuid; END; $$;
CREATE OR REPLACE FUNCTION pg_temp.back(n int, q numeric) RETURNS jsonb LANGUAGE sql AS
$$ SELECT public.warehouse_receive_customer_return(jsonb_build_object('customer_id', pg_temp.c(n), 'all_products', true,
     'items', jsonb_build_array(jsonb_build_object('product_id', 'de300000-0000-0000-0000-00000000000' || n, 'quantity', q)))) $$;
CREATE OR REPLACE FUNCTION pg_temp.is(n int, adv numeric, owed numeric, msg text) RETURNS void LANGUAGE plpgsql AS $$
DECLARE r record; l record; BEGIN
  SELECT credit_balance a, outstanding_balance o, (SELECT COALESCE(SUM(outstanding),0) FROM debts WHERE customer_id = pg_temp.c(n)) d
    INTO r FROM customers WHERE id = pg_temp.c(n);
  SELECT credit_after a, debt_after o INTO l FROM customer_account_transactions WHERE customer_id = pg_temp.c(n) ORDER BY seq DESC LIMIT 1;
  PERFORM pg_temp.check(r.a = adv AND r.o = owed AND r.d = owed AND l.a = adv AND l.o = owed, msg || ': ' || r::text || l::text);
  PERFORM pg_temp.check(NOT EXISTS (SELECT 1 FROM sales WHERE customer_id = pg_temp.c(n) AND deleted_at IS NULL
                                     AND amount_paid + credit_applied + balance <> grand_total), msg || ': invoices add up');
END; $$;

-- @@ Test 1: Lugbe -- returned goods paid from the advance give the advance back; the next supply is fully covered
DO $$
DECLARE r jsonb; s uuid;
BEGIN
  PERFORM pg_temp.pay(1, 5340000);
  PERFORM pg_temp.sell(1, 1, 2025000);
  PERFORM pg_temp.sell(1, 300, 2550);
  PERFORM pg_temp.sell(1, 300, 2550);
  s := pg_temp.sell(1, 300, 2650);
  PERFORM pg_temp.is(1, 990000, 0, 'before the return');
  r := pg_temp.back(1, 300);
  PERFORM pg_temp.check((r->>'credit_added')::numeric = 795000 AND (r->>'cleared')::numeric = 0, r::text);
  PERFORM pg_temp.check((SELECT credit_applied = 0 AND grand_total = 0 FROM sales WHERE id = s), 'invoice released');
  PERFORM pg_temp.is(1, 1785000, 0, 'advance back');
  PERFORM pg_temp.sell(1, 400, 2550);
  PERFORM pg_temp.is(1, 765000, 0, 'next supply covered');
END $$;

-- @@ Test 2: Kubwa -- the same, part of a supply
DO $$
BEGIN
  PERFORM pg_temp.pay(2, 1000000);
  PERFORM pg_temp.sell(2, 300, 2550);
  PERFORM pg_temp.back(2, 100);
  PERFORM pg_temp.is(2, 490000, 0, 'water');
END $$;

-- @@ Test 3: the state found live is put right (return cleared, next supply owing 30,000), once
DO $$
DECLARE v_num text; s uuid; n uuid;
BEGIN
  -- As the old functions left it.
  v_num := (SELECT regexp_replace(return_number, '-1$', '') FROM sales_returns WHERE customer_id = pg_temp.c(1));
  s := (SELECT sale_id FROM sales_returns WHERE customer_id = pg_temp.c(1));
  n := (SELECT id FROM sales WHERE customer_id = pg_temp.c(1) AND grand_total = 1020000);
  UPDATE sales SET credit_applied = 795000 WHERE id = s;
  UPDATE sales SET credit_applied = 990000, balance = 30000 WHERE id = n;
  INSERT INTO debts(factory_id, customer_id, sale_id, total_amount, amount_paid, outstanding, status)
  VALUES (pg_temp.f(1), pg_temp.c(1), n, 1020000, 0, 30000, 'partial');
  UPDATE customers SET credit_balance = 0, outstanding_balance = 30000 WHERE id = pg_temp.c(1);
  PERFORM public._customer_ledger_post(pg_temp.f(1), pg_temp.c(1), 'CREDIT_ADJUSTMENT', 'sales_return', gen_random_uuid(),
    NULL, NULL, NULL, 0, 0, 0, -765000, 30000, NULL, 'Returned products cleared off the account (' || v_num || ')',
    'No advance kept: 795000.00 cleared (nothing else owed)', NULL, NULL, NULL);
  PERFORM public._repair_returned_advances();
  PERFORM pg_temp.is(1, 765000, 0, 'put right');
  PERFORM pg_temp.check((SELECT credit_applied = 1020000 AND balance = 0 FROM sales WHERE id = n), '16 Dec invoice covered');
  PERFORM public._repair_returned_advances();
  PERFORM pg_temp.is(1, 765000, 0, 'again: no change');
END $$;

-- @@ Test 4 setup: both an advance and a debt, left by any transaction
INSERT INTO debts(factory_id, customer_id, total_amount, amount_paid, outstanding, status)
VALUES (pg_temp.f(2), pg_temp.c(2), 500000, 0, 500000, 'unpaid');
DO $$ BEGIN
  PERFORM public._customer_ledger_post(pg_temp.f(2), pg_temp.c(2), 'DEBIT_ADJUSTMENT', 'test', gen_random_uuid(),
    NULL, NULL, NULL, 0, 0, 0, 0, 500000, NULL, 'b/f', NULL, NULL, NULL, NULL);
  UPDATE customers SET outstanding_balance = 500000 WHERE id = pg_temp.c(2);
END $$;

-- @@ Test 4: the advance was taken off it by itself
SELECT pg_temp.is(2, 0, 10000, 'auto');

-- @@ Test 5: Lugbe goods on no sale still leave no advance, and don't touch the customer's own
DO $$
DECLARE r jsonb;
BEGIN
  r := public.warehouse_receive_customer_return(jsonb_build_object('customer_id', pg_temp.c(1), 'all_products', true,
     'items', jsonb_build_array(jsonb_build_object('product_id', 'de300000-0000-0000-0000-000000000001', 'quantity', 1002))));
  -- 1,001 bought and still out, all paid from the advance (4,575,000); the 1 pack on no sale is cleared.
  PERFORM pg_temp.check((r->>'cleared')::numeric = 2550, r::text);
  PERFORM pg_temp.is(1, 5340000, 0, 'all their own money back, nothing for the extra pack');
END $$;
