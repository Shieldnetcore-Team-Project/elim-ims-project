-- ============================================================================
-- Acceptance tests: 20261205120000_lugbe_distributor_returns_no_advance.sql
-- A Lugbe distributor: a paid invoice (2 packs) and an unpaid one (1,000),
-- plus 500 brought forward. Returns leave no advance; the value comes off
-- what they owe, oldest first, and the rest is cleared.
-- ============================================================================

INSERT INTO auth.users(id, email) VALUES ('ae100000-0000-0000-0000-000000000001', 'admin@lugbe-ret');
INSERT INTO user_roles(user_id, role, factory_id) VALUES
  ('ae100000-0000-0000-0000-000000000001', 'super_admin', NULL)
ON CONFLICT DO NOTHING;
INSERT INTO products(id, factory_id, name, unit, unit_price, current_stock, product_type)
SELECT 'de100000-0000-0000-0000-000000000001', id, 'LRT 75cl', 'Pack', 300, 50, 'finished'
  FROM factories WHERE code = 'lugbe';
INSERT INTO customers(id, factory_id, name, registered, sales_rep_id, outstanding_balance, credit_balance)
SELECT 'ce100000-0000-0000-0000-000000000001', id, 'LRT Distributor', true, NULL, 1500, 0
  FROM factories WHERE code = 'lugbe';
INSERT INTO debts(id, factory_id, customer_id, sale_id, total_amount, amount_paid, outstanding, status, created_at)
SELECT 'db100000-0000-0000-0000-000000000001', id, 'ce100000-0000-0000-0000-000000000001', NULL, 500, 0, 500, 'unpaid',
       now() - interval '10 days'
  FROM factories WHERE code = 'lugbe';
-- Paid sale: 2 packs.
INSERT INTO sales(id, factory_id, invoice_number, sale_date, customer_id, customer_name, subtotal, discount, vat,
                  grand_total, amount_paid, balance, payment_method, status, created_at)
SELECT '5e100000-0000-0000-0000-000000000001', id, 'LRT-1', CURRENT_DATE - 2,
       'ce100000-0000-0000-0000-000000000001', 'LRT Distributor', 600, 0, 0, 600, 600, 0, 'cash', 'posted',
       now() - interval '2 days'
  FROM factories WHERE code = 'lugbe';
INSERT INTO sale_items(sale_id, product_id, quantity, unit_price, discount, line_total) VALUES
  ('5e100000-0000-0000-0000-000000000001', 'de100000-0000-0000-0000-000000000001', 2, 300, 0, 600);
-- Unpaid sale: 1,000 of something else (no 75cl).
INSERT INTO sales(id, factory_id, invoice_number, sale_date, customer_id, customer_name, subtotal, discount, vat,
                  grand_total, amount_paid, balance, payment_method, status, created_at)
SELECT '5e100000-0000-0000-0000-000000000002', id, 'LRT-2', CURRENT_DATE - 1,
       'ce100000-0000-0000-0000-000000000001', 'LRT Distributor', 1000, 0, 0, 1000, 0, 1000, 'cash', 'posted',
       now() - interval '1 day'
  FROM factories WHERE code = 'lugbe';
INSERT INTO debts(id, factory_id, customer_id, sale_id, total_amount, amount_paid, outstanding, status, created_at)
SELECT 'db100000-0000-0000-0000-000000000002', id, 'ce100000-0000-0000-0000-000000000001',
       '5e100000-0000-0000-0000-000000000002', 1000, 0, 1000, 'unpaid', now() - interval '1 day'
  FROM factories WHERE code = 'lugbe';

CREATE OR REPLACE FUNCTION pg_temp.check(p_ok boolean, p_msg text) RETURNS void LANGUAGE plpgsql AS $$
BEGIN IF p_ok IS NOT TRUE THEN RAISE EXCEPTION 'ASSERTION FAILED: %', p_msg; END IF; END;
$$;

-- @@ Test 1: 2 packs back on the paid invoice -- 600 off the b/f (500) then the unpaid invoice (100), no advance
DO $$
DECLARE r jsonb;
BEGIN
  PERFORM set_config('test.uid', 'ae100000-0000-0000-0000-000000000001', false);
  r := public.warehouse_receive_customer_return(jsonb_build_object(
         'customer_id', 'ce100000-0000-0000-0000-000000000001', 'all_products', true,
         'items', jsonb_build_array(jsonb_build_object('product_id', 'de100000-0000-0000-0000-000000000001', 'quantity', 2))));
  PERFORM pg_temp.check((r->>'value')::numeric = 600 AND (r->>'credit_added')::numeric = 0
                        AND (r->>'debt_reduced')::numeric = 600, 'money: ' || r::text);
  PERFORM pg_temp.check((SELECT current_stock FROM products WHERE id = 'de100000-0000-0000-0000-000000000001') = 52, 'stock +2');
  PERFORM pg_temp.check((SELECT credit_balance FROM customers WHERE id = 'ce100000-0000-0000-0000-000000000001') = 0, 'no advance');
  PERFORM pg_temp.check((SELECT outstanding_balance FROM customers WHERE id = 'ce100000-0000-0000-0000-000000000001') = 900, 'owes 900');
  PERFORM pg_temp.check((SELECT status FROM debts WHERE id = 'db100000-0000-0000-0000-000000000001') = 'paid', 'b/f cleared');
  PERFORM pg_temp.check((SELECT outstanding FROM debts WHERE id = 'db100000-0000-0000-0000-000000000002') = 900
                        AND (SELECT balance FROM sales WHERE id = '5e100000-0000-0000-0000-000000000002') = 900
                        AND (SELECT credit_applied FROM sales WHERE id = '5e100000-0000-0000-0000-000000000002') = 100,
                        'unpaid invoice down 100');
  PERFORM pg_temp.check((SELECT SUM(credit_added) FROM sales_returns WHERE customer_id = 'ce100000-0000-0000-0000-000000000001') = 0
                        AND (SELECT SUM(debt_reduced) FROM sales_returns WHERE customer_id = 'ce100000-0000-0000-0000-000000000001') = 600,
                        'return rows: no credit');
  PERFORM pg_temp.check((SELECT credit_after FROM customer_account_transactions
                          WHERE customer_id = 'ce100000-0000-0000-0000-000000000001' ORDER BY seq DESC LIMIT 1) = 0, 'ledger: no advance');
END $$;

-- @@ Test 2: more than they owe by hand -- 900 cleared, the rest dropped, still no advance
DO $$
DECLARE r jsonb;
BEGIN
  PERFORM set_config('test.uid', 'ae100000-0000-0000-0000-000000000001', false);
  r := public.warehouse_receive_customer_return(jsonb_build_object(
         'customer_id', 'ce100000-0000-0000-0000-000000000001', 'all_products', true,
         'items', jsonb_build_array(jsonb_build_object('product_id', 'de100000-0000-0000-0000-000000000001', 'quantity', 5))));
  -- 5 x 300 on no sale: no sale-less debt left, so the core made it all credit; 900 off LRT-2, 600 cleared.
  PERFORM pg_temp.check((r->>'credit_added')::numeric = 0, 'money: ' || r::text);
  PERFORM pg_temp.check((SELECT credit_balance FROM customers WHERE id = 'ce100000-0000-0000-0000-000000000001') = 0
                        AND (SELECT outstanding_balance FROM customers WHERE id = 'ce100000-0000-0000-0000-000000000001') = 0,
                        'nothing owed, no advance');
  PERFORM pg_temp.check((SELECT status FROM debts WHERE id = 'db100000-0000-0000-0000-000000000002') = 'paid', 'LRT-2 paid');
  PERFORM pg_temp.check((SELECT current_stock FROM products WHERE id = 'de100000-0000-0000-0000-000000000001') = 57, 'stock +5');
END $$;

-- @@ Test 3: an older advance from a return is cleared by the fix (re-run the helper on a hand-made one)
DO $$
DECLARE r jsonb;
BEGIN
  PERFORM set_config('test.uid', 'ae100000-0000-0000-0000-000000000001', false);
  UPDATE customers SET credit_balance = 300 WHERE id = 'ce100000-0000-0000-0000-000000000001';
  UPDATE sales_returns SET credit_added = 300
   WHERE id = (SELECT id FROM sales_returns WHERE customer_id = 'ce100000-0000-0000-0000-000000000001'
                ORDER BY created_at DESC LIMIT 1);
  r := public._lugbe_distributor_return_no_advance(
         (SELECT split_part(return_number, '-', 1) || '-' || split_part(return_number, '-', 2) || '-' || split_part(return_number, '-', 3)
            FROM sales_returns WHERE credit_added = 300 LIMIT 1), auth.uid());
  PERFORM pg_temp.check((r->>'cleared')::numeric = 300, 'cleared: ' || r::text);
  PERFORM pg_temp.check((SELECT credit_balance FROM customers WHERE id = 'ce100000-0000-0000-0000-000000000001') = 0, 'advance gone');
END $$;
