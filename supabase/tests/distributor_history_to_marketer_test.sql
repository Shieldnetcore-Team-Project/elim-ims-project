-- ============================================================================
-- Acceptance tests: distributor_history_to_marketer
-- (20261204210000_courage_sunday_history_to_marketer.sql)
-- ============================================================================

CREATE OR REPLACE FUNCTION pg_temp.check(p_ok boolean, p_msg text) RETURNS void LANGUAGE plpgsql AS $$
BEGIN IF p_ok IS NOT TRUE THEN RAISE EXCEPTION 'ASSERTION FAILED: %', p_msg; END IF; END;
$$;

INSERT INTO auth.users(id, email) VALUES ('a8800000-0000-0000-0000-000000000001', 'admin@dhm');
INSERT INTO user_roles(user_id, role) VALUES ('a8800000-0000-0000-0000-000000000001', 'super_admin') ON CONFLICT DO NOTHING;
SELECT set_config('test.uid', 'a8800000-0000-0000-0000-000000000001', false);

-- @@ Test 1: the migration moved Courage's and Sunday Obele's Lugbe records
DO $$
DECLARE v_f uuid := (SELECT id FROM factories WHERE code = 'lugbe');
BEGIN
  PERFORM pg_temp.check((SELECT count(*) FROM marketer_former_accounts f
                           JOIN customers c ON c.id = f.customer_id
                           JOIN sales_reps r ON r.id = f.sales_rep_id
                          WHERE f.factory_id = v_f AND c.sales_rep_id = r.id AND NOT c.registered
                            AND r.full_name IN ('Courage Omohan', 'Sunday Obele')) = 2, 'both moved');
  PERFORM pg_temp.check(NOT EXISTS (SELECT 1 FROM customers WHERE factory_id = v_f AND registered
                                     AND name ~* '\m(courage|obele)\M'), 'off the distributor list');
END $$;

-- @@ Test 2: invoices, debts (incl. b/f), payments and jugs follow; cards not inflated
DO $$
DECLARE
  v_f uuid := (SELECT id FROM factories WHERE code = 'lugbe');
  v_rep uuid := gen_random_uuid();
  v_c uuid := gen_random_uuid();
  v_s uuid := gen_random_uuid();
  v_ct uuid;
  r jsonb; a jsonb;
BEGIN
  INSERT INTO sales_reps(id, factory_id, full_name, status, kind) VALUES (v_rep, v_f, 'Test Mover', 'active', 'rep');
  INSERT INTO customers(id, factory_id, name, registered, outstanding_balance) VALUES (v_c, v_f, 'Test Mover', true, 0);
  INSERT INTO sales(id, factory_id, invoice_number, sale_date, customer_id, customer_name, subtotal, grand_total,
                    amount_paid, balance, status)
  VALUES (v_s, v_f, 'INV-MOVE-1', '2026-12-01', v_c, 'Test Mover', 50000, 50000, 30000, 20000, 'posted');
  INSERT INTO debts(factory_id, customer_id, sale_id, total_amount, amount_paid, outstanding, status)
  VALUES (v_f, v_c, v_s, 50000, 30000, 20000, 'partial');
  INSERT INTO debts(factory_id, customer_id, sale_id, total_amount, amount_paid, outstanding, status)
  VALUES (v_f, v_c, NULL, 10000, 4000, 6000, 'partial');
  INSERT INTO payments_received(factory_id, receipt_number, customer_id, sale_id, amount, payment_method, payment_date)
  VALUES (v_f, 'RCP-MOVE-1', v_c, v_s, 30000, 'pos', '2026-12-02');
  PERFORM pg_temp.check((SELECT account_rep_id FROM sales WHERE id = v_s) IS NULL, 'distributor sale has no marketer');

  SELECT id INTO v_ct FROM container_types WHERE factory_id = v_f AND name ~* 'jug|dispenser' LIMIT 1;
  IF v_ct IS NOT NULL THEN
    INSERT INTO container_movements(factory_id, container_type_id, from_type, to_type, to_id, quantity, source)
    VALUES (v_f, v_ct, 'warehouse', 'customer', v_c, 3, 'issue');
  END IF;

  r := public._move_distributor_to_marketer(v_c, v_rep, 'test move');
  PERFORM pg_temp.check((r->>'sales')::int = 1 AND (r->>'debts')::int = 2 AND (r->>'payments')::int = 1, 'counts ' || r::text);
  PERFORM pg_temp.check((SELECT account_rep_id FROM sales WHERE id = v_s) = v_rep, 'sale on marketer');
  PERFORM pg_temp.check((SELECT sales_rep_id FROM sales WHERE id = v_s) IS NULL, 'sold direct, not van');
  PERFORM pg_temp.check((SELECT count(*) FROM debts WHERE customer_id = v_c AND account_rep_id = v_rep) = 2, 'debts on marketer');
  PERFORM pg_temp.check((SELECT account_rep_id FROM payments_received WHERE receipt_number = 'RCP-MOVE-1') = v_rep, 'payment on marketer');
  PERFORM pg_temp.check((SELECT sales_rep_id FROM customers WHERE id = v_c) = v_rep, 'customer is the marketer''s');
  PERFORM pg_temp.check(NOT (SELECT registered FROM customers WHERE id = v_c), 'off distributor list');
  IF v_ct IS NOT NULL THEN
    PERFORM pg_temp.check((SELECT balance FROM container_balances WHERE holder_type = 'sales_rep' AND holder_id = v_rep) = 3, 'jugs moved');
    PERFORM pg_temp.check(NOT EXISTS (SELECT 1 FROM container_balances WHERE holder_type = 'customer' AND holder_id = v_c), 'customer holds none');
  END IF;

  -- Marketer page figures.
  a := public._marketer_figures(v_rep, NULL, NULL);
  PERFORM pg_temp.check((a->'sales'->>'value')::numeric = 50000, 'sales value ' || (a->'sales')::text);
  PERFORM pg_temp.check((a->'collections'->>'total')::numeric = 30000, 'collected');
  PERFORM pg_temp.check((a->>'unremitted')::numeric = 0, 'nothing unremitted');
  PERFORM pg_temp.check((a->'debt'->>'outstanding')::numeric = 26000, 'debt ' || (a->'debt')::text);

  -- Account cards: paid straight to the factory, nothing owed by the marketer.
  a := public.rep_sales_account(v_rep, NULL, NULL);
  PERFORM pg_temp.check((a->>'sales_booked')::numeric = 50000, 'booked ' || a::text);
  PERFORM pg_temp.check((a->>'credit_outstanding')::numeric = 26000, 'credit ' || a::text);
  PERFORM pg_temp.check((a->>'paid_to_factory')::numeric = 34000, 'paid to factory ' || a::text);
  PERFORM pg_temp.check((a->>'balance_owed')::numeric = 0, 'balance owed ' || a::text);

  -- Again: nothing more.
  r := public._move_distributor_to_marketer(v_c, v_rep, 'test move');
  PERFORM pg_temp.check((r->>'already_moved')::boolean, 'rerun is a no-op');
END $$;
