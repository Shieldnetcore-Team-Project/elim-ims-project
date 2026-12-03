-- Acceptance test: 20261203200000 rep_sales_account -- the marketer cards from the sales booked.
INSERT INTO factories(id, code, name) VALUES ('f9d60000-0000-0000-0000-000000000001', 'rsafac', 'RSA Factory');
INSERT INTO auth.users(id, email) VALUES ('a9d60000-0000-0000-0000-000000000001', 'admin@rsa');
INSERT INTO user_roles(user_id, role) VALUES ('a9d60000-0000-0000-0000-000000000001', 'super_admin') ON CONFLICT DO NOTHING;
INSERT INTO sales_reps(id, factory_id, full_name, status, kind) VALUES
  ('c9d60000-0000-0000-0000-000000000001', 'f9d60000-0000-0000-0000-000000000001', 'RSA Rep', 'active', 'rep');
SELECT set_config('test.uid', 'a9d60000-0000-0000-0000-000000000001', false);

CREATE OR REPLACE FUNCTION pg_temp.check(p_ok boolean, p_msg text) RETURNS void LANGUAGE plpgsql AS $$
BEGIN IF p_ok IS NOT TRUE THEN RAISE EXCEPTION 'ASSERTION FAILED: %', p_msg; END IF; END;
$$;

-- @@ Test 1: sales 1,000,000 (300,000 unpaid), credit b/f 100,000 (40,000 unpaid), remitted 700,000 -> owes 60,000
DO $$
DECLARE f uuid := 'f9d60000-0000-0000-0000-000000000001'; r uuid := 'c9d60000-0000-0000-0000-000000000001'; j jsonb;
BEGIN
  INSERT INTO sales(id, factory_id, invoice_number, sale_date, sales_rep_id, customer_name, subtotal, grand_total, amount_paid, balance, status)
  VALUES ('d9d60000-0000-0000-0000-000000000001', f, 'RSA-1', '2026-12-01', r, 'A', 600000, 600000, 600000, 0, 'posted'),
         ('d9d60000-0000-0000-0000-000000000002', f, 'RSA-2', '2026-12-02', r, 'B', 400000, 400000, 100000, 300000, 'posted');
  INSERT INTO debts(factory_id, sale_id, sales_rep_id, total_amount, amount_paid, outstanding, status)
  VALUES (f, 'd9d60000-0000-0000-0000-000000000002', r, 400000, 100000, 300000, 'partial'),
         (f, NULL, r, 100000, 60000, 40000, 'partial');
  INSERT INTO rep_remittances(factory_id, sales_rep_id, amount, remittance_date, remittance_number)
  VALUES (f, r, 700000, '2026-12-02', 'RSA-R-1');
  j := public.rep_sales_account(r, NULL, NULL);
  PERFORM pg_temp.check((j->>'sales_count')::int = 2 AND (j->>'sales_booked')::numeric = 1000000
    AND (j->>'credit_outstanding')::numeric = 340000 AND (j->>'paid_by_customers')::numeric = 760000
    AND (j->>'cash_remitted')::numeric = 700000 AND (j->>'balance_owed')::numeric = 60000, j::text);
  -- 1 Dec only: one sale fully paid, no remittance that day -> owes 600,000 (b/f outside the day)
  j := public.rep_sales_account(r, '2026-12-01', '2026-12-01');
  PERFORM pg_temp.check((j->>'sales_booked')::numeric = 600000 AND (j->>'credit_on_sales')::numeric = 0
    AND (j->>'cash_remitted')::numeric = 0, j::text);
END $$;
