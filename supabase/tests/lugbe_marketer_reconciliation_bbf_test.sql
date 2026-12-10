-- ============================================================================
-- Acceptance tests: 20261210100000_lugbe_marketer_reconciliation_bbf.sql
--   A Lugbe marketer's account reconciliation starts from the customers'
--   credit b/f (30 Nov) and balances at 0 before any posting; Kubwa's is
--   unchanged.
-- ============================================================================

INSERT INTO auth.users(id, email) VALUES ('a7600000-0000-0000-0000-000000000001', 'admin@lrb');
INSERT INTO user_roles(user_id, role) VALUES ('a7600000-0000-0000-0000-000000000001', 'super_admin') ON CONFLICT DO NOTHING;
SELECT set_config('test.uid', 'a7600000-0000-0000-0000-000000000001', false);

CREATE OR REPLACE FUNCTION pg_temp.check(p_ok boolean, p_msg text) RETURNS void LANGUAGE plpgsql AS $$
BEGIN IF p_ok IS NOT TRUE THEN RAISE EXCEPTION 'ASSERTION FAILED: %', p_msg; END IF; END;
$$;

-- @@ Test 1: Lugbe -- b/f added, account at 0 with no postings
DO $$
DECLARE
  m uuid := (SELECT r.id FROM sales_reps r JOIN factories f ON f.id = r.factory_id
              WHERE f.code = 'lugbe' AND r.full_name = 'Ameh Samuel');
  s jsonb;
BEGIN
  s := public.rep_account_summary(m);
  PERFORM pg_temp.check((s->>'credit_bf')::numeric = 803000, 'b/f: ' || s::text);
  PERFORM pg_temp.check((s->>'credit_outstanding')::numeric = 803000, 'credit: ' || s::text);
  PERFORM pg_temp.check((s->>'net_balance_owed')::numeric = 0, 'balance: ' || s::text);
  -- Before 30 Nov there was no b/f yet.
  s := public.rep_account_summary(m, NULL, DATE '2026-11-29');
  PERFORM pg_temp.check((s->>'credit_bf')::numeric = 0, 'before 30 Nov: ' || s::text);
END $$;

-- @@ Test 2: Kubwa -- a debt with no invoice is not added
DO $$
DECLARE
  f uuid := (SELECT id FROM factories WHERE code = 'water');
  m uuid;
  c uuid;
  s jsonb;
BEGIN
  INSERT INTO sales_reps(factory_id, full_name, status, kind) VALUES (f, 'LRB Kubwa Marketer', 'active', 'rep') RETURNING id INTO m;
  INSERT INTO customers(factory_id, name, sales_rep_id, registered) VALUES (f, 'LRB Kubwa Customer', m, true) RETURNING id INTO c;
  INSERT INTO debts(factory_id, customer_id, sale_id, sales_rep_id, total_amount, amount_paid, outstanding, status)
  VALUES (f, c, NULL, m, 50000, 0, 50000, 'unpaid');
  s := public.rep_account_summary(m);
  PERFORM pg_temp.check((s->>'credit_bf')::numeric = 0, 'Kubwa b/f: ' || s::text);
  PERFORM pg_temp.check((s->>'net_balance_owed')::numeric = -50000, 'Kubwa as before: ' || s::text);
END $$;
