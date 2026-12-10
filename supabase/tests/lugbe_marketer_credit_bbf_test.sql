-- ============================================================================
-- Acceptance tests: lugbe_marketer_credit_bbf
-- (20261203100000_lugbe_marketer_credit_bbf.sql)
--
-- The migration itself already ran the load against the five Lugbe marketers
-- added by 20261201170000. Balances sit on each marketer's account, in Lugbe
-- only, dated 30 Nov 2026, and a re-run adds nothing.
-- ============================================================================

CREATE OR REPLACE FUNCTION pg_temp.check(p_ok boolean, p_msg text) RETURNS void LANGUAGE plpgsql AS $$
BEGIN IF p_ok IS NOT TRUE THEN RAISE EXCEPTION 'ASSERTION FAILED: %', p_msg; END IF; END;
$$;

-- @@ Test 1: every balance lands on its Lugbe marketer's account
DO $$
DECLARE
  v_f uuid := (SELECT id FROM factories WHERE code = 'lugbe');
  r jsonb;
BEGIN
  PERFORM pg_temp.check((SELECT sum(d.outstanding) FROM debts d JOIN sales_reps s ON s.id = d.account_rep_id
                          WHERE s.factory_id = v_f AND s.full_name = x.n AND d.sale_id IS NULL) = x.amt, x.n)
    FROM (VALUES ('Ameh Samuel', 803000), ('Cheers Benson', 151400), ('Usman Stephen', 627950), -- as corrected by 20261210090000
                 ('Obinna Kalu', 124200), ('Ezra Daniel', 370750)) AS x(n, amt);
  -- Marketers' customers only: office-delivery balances (20261204100000) are
  -- on no marketer's account.
  PERFORM pg_temp.check((SELECT count(*) FROM debts WHERE factory_id = v_f AND sale_id IS NULL
                          AND account_rep_id IS NOT NULL
                          AND (created_at AT TIME ZONE 'UTC')::date = '2026-11-30') = 17, 'fourteen balances + three Nov-sheet lines dated 30 Nov');
  PERFORM pg_temp.check((SELECT sum(outstanding_balance) FROM customers WHERE factory_id = v_f
                          AND sales_rep_id IS NOT NULL) = 2077300, 'customers owe 2,077,300');
  PERFORM pg_temp.check((SELECT s.full_name FROM customers c JOIN sales_reps s ON s.id = c.sales_rep_id
                          WHERE c.factory_id = v_f AND c.name = 'Amala to real') = 'Ezra Daniel', 'customer under marketer');
  PERFORM pg_temp.check(NOT EXISTS (SELECT 1 FROM debts d JOIN factories f ON f.id = d.factory_id
                                     WHERE f.code = 'water' AND (d.created_at AT TIME ZONE 'UTC')::date = '2026-11-30'), 'Kubwa untouched');
  -- Re-run adds nothing.
  r := public._lugbe_marketer_credit_bbf_20261130();
  PERFORM pg_temp.check((r->>'balances')::int = 0, 'rerun: ' || r::text);
END $$;
