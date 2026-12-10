-- ============================================================================
-- Acceptance tests: lugbe_marketer_bbf_nov_sheet
-- (20261210090000_lugbe_marketer_bbf_to_nov_sheet.sql)
--
-- The migration already ran on top of the 3 Dec load: each Lugbe marketer's
-- customers' credit b/f now equals the accountant's November sheet, payments
-- already made stay, a re-run changes nothing, Kubwa is untouched.
-- ============================================================================

CREATE OR REPLACE FUNCTION pg_temp.check(p_ok boolean, p_msg text) RETURNS void LANGUAGE plpgsql AS $$
BEGIN IF p_ok IS NOT TRUE THEN RAISE EXCEPTION 'ASSERTION FAILED: %', p_msg; END IF; END;
$$;

-- @@ Test 1: totals per marketer equal the sheet's 30 Nov NEW BAL
DO $$
DECLARE
  v_f uuid := (SELECT id FROM factories WHERE code = 'lugbe');
BEGIN
  PERFORM pg_temp.check((SELECT sum(d.total_amount) FROM debts d JOIN sales_reps s ON s.id = d.account_rep_id
                          WHERE s.factory_id = v_f AND s.full_name = x.n AND d.sale_id IS NULL) = x.amt, x.n)
    FROM (VALUES ('Ameh Samuel', 803000), ('Cheers Benson', 151400), ('Usman Stephen', 627950),
                 ('Obinna Kalu', 124200), ('Ezra Daniel', 370750)) AS x(n, amt);
  PERFORM pg_temp.check((SELECT d.total_amount FROM debts d JOIN customers c ON c.id = d.customer_id
                          WHERE c.factory_id = v_f AND c.name = 'Alders Store' AND d.sale_id IS NULL) = 432000, 'Alders 432,000');
  PERFORM pg_temp.check((SELECT outstanding_balance FROM customers
                          WHERE factory_id = v_f AND name = 'Emmanuel Store') = 132500, 'Emmanuel Store 132,500');
  PERFORM pg_temp.check((SELECT outstanding_balance FROM customers
                          WHERE factory_id = v_f AND name = 'Cheers Benson - Nov b/f (customer to be named)') = 48400,
                        'Cheers unnamed 48,400');
  -- Ledger agrees with the cached balance on a corrected customer.
  PERFORM pg_temp.check((SELECT t.debt_after FROM customer_account_transactions t JOIN customers c ON c.id = t.customer_id
                          WHERE c.factory_id = v_f AND c.name = 'Alders Store' ORDER BY t.seq DESC LIMIT 1) = 432000,
                        'Alders ledger 432,000');
  PERFORM pg_temp.check(NOT EXISTS (SELECT 1 FROM customers c JOIN factories f ON f.id = c.factory_id
                                     WHERE f.code = 'water' AND c.name LIKE '%Nov b/f%'), 'Kubwa untouched');
END $$;

-- @@ Test 2: a re-run changes nothing and reports every Lugbe marketer
DO $$
DECLARE
  v_f uuid := (SELECT id FROM factories WHERE code = 'lugbe');
  v_before numeric := (SELECT sum(outstanding_balance) FROM customers WHERE factory_id = v_f);
  v_rows int;
BEGIN
  SELECT count(*) INTO v_rows FROM public._lugbe_marketer_bbf_nov_sheet_20261209() r
   WHERE r.note = 'Already corrected -- nothing changed';
  PERFORM pg_temp.check(v_rows >= 5, 'rows: ' || v_rows);
  PERFORM pg_temp.check((SELECT sum(outstanding_balance) FROM customers WHERE factory_id = v_f) = v_before, 'no change');
  PERFORM pg_temp.check((SELECT credit_bf_30_nov FROM public._lugbe_marketer_bbf_nov_sheet_20261209()
                          WHERE marketer = 'Ameh Samuel') = 803000, 'report Ameh');
END $$;
