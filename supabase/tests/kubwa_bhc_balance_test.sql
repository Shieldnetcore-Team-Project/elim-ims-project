-- Acceptance tests: 20261208090000_kubwa_bhc_balance_not_h_medix.sql
-- The migrations have already loaded the sheet and made the correction. Test 2
-- puts the line back on H-Medix, with a payment on it and later activity on
-- both accounts, and corrects it again.
CREATE OR REPLACE FUNCTION pg_temp.check(p_ok boolean, p_msg text) RETURNS void LANGUAGE plpgsql AS $$
BEGIN IF p_ok IS NOT TRUE THEN RAISE EXCEPTION 'ASSERTION FAILED: %', p_msg; END IF; END;
$$;
CREATE TEMP TABLE k AS
SELECT (SELECT customer_id FROM customer_account_transactions WHERE idempotency_key = 'bbf-office-kubwa-20261028-3') AS hm,
       (SELECT customer_id FROM customer_account_transactions WHERE idempotency_key = 'bbf-office-kubwa-20261028-4') AS bhc,
       (SELECT debt_id FROM customer_account_transactions WHERE idempotency_key = 'bbf-office-kubwa-20261028-3') AS d3,
       (SELECT debt_id FROM customer_account_transactions WHERE idempotency_key = 'bbf-office-kubwa-20261028-4') AS d4,
       (SELECT id FROM factories WHERE code = 'water') AS f;
CREATE OR REPLACE FUNCTION pg_temp.agrees(p uuid) RETURNS boolean LANGUAGE sql AS $$
  SELECT c.outstanding_balance = (SELECT SUM(outstanding) FROM debts WHERE customer_id = p)
     AND c.outstanding_balance = (SELECT debt_after FROM customer_account_transactions WHERE customer_id = p ORDER BY seq DESC LIMIT 1)
     AND NOT EXISTS (SELECT 1 FROM (SELECT debt_after, SUM(debt_delta) OVER (ORDER BY seq) AS run
                                      FROM customer_account_transactions WHERE customer_id = p) x WHERE run <> debt_after)
    FROM customers c WHERE c.id = p;
$$;

-- @@ Test 1: H-Medix owes 9,490,950, British High Commission 5,128,727.98
DO $$
DECLARE r record;
BEGIN
  SELECT * INTO r FROM k;
  PERFORM pg_temp.check((SELECT name FROM customers WHERE id = r.bhc) ILIKE 'british high commission', 'moved to BHC');
  PERFORM pg_temp.check((SELECT outstanding_balance FROM customers WHERE id = r.hm) = 9490950, 'H-Medix');
  PERFORM pg_temp.check((SELECT outstanding_balance FROM customers WHERE id = r.bhc) = 5128727.98, 'BHC');
  PERFORM pg_temp.check(pg_temp.agrees(r.hm) AND pg_temp.agrees(r.bhc), 'ledger, debts and balance agree');
  PERFORM pg_temp.check((SELECT bool_and(note LIKE 'Already%') FROM public._kubwa_bhc_balance_20261208()), 'second run changes nothing');
  PERFORM pg_temp.check((SELECT outstanding_balance FROM customers WHERE id = r.bhc) = 5128727.98, 'still the same');
END $$;

-- @@ Test 2: with a payment on the wrong balance and later activity on both
DO $$
DECLARE r record; v_pay uuid := gen_random_uuid(); v_pay2 uuid := gen_random_uuid();
BEGIN
  SELECT * INTO r FROM k;
  -- As the live books stood before the correction.
  ALTER TABLE customer_account_transactions DISABLE TRIGGER trg_cat_immutable;
  UPDATE customer_account_transactions SET customer_id = r.hm, debt_after = 14619677.98 WHERE debt_id = r.d4;
  ALTER TABLE customer_account_transactions ENABLE TRIGGER trg_cat_immutable;
  UPDATE debts SET customer_id = r.hm WHERE id = r.d4;
  UPDATE customers SET outstanding_balance = 14619677.98 WHERE id = r.hm;
  UPDATE customers SET outstanding_balance = 0 WHERE id = r.bhc;
  INSERT INTO payments_received(id, factory_id, receipt_number, customer_id, amount, payment_method, payment_date)
  VALUES (v_pay, r.f, 'RCP-BHC-T1', r.hm, 1000000, 'transfer', '2026-12-06');
  PERFORM public._customer_receive_money(r.f, r.hm, 1000000, 'transfer', '2026-12-06', NULL, NULL, v_pay, 'RCP-BHC-T1', r.d4, 'payment', NULL);
  INSERT INTO debts(factory_id, customer_id, total_amount, outstanding, status) VALUES (r.f, r.bhc, 50000, 50000, 'unpaid');
  UPDATE customers SET outstanding_balance = 50000 WHERE id = r.bhc;
  PERFORM public._customer_ledger_post(r.f, r.bhc, 'DEBIT_ADJUSTMENT', 'test', gen_random_uuid(), NULL, NULL, NULL,
                                       0, 0, 0, 0, 50000, NULL, 'later', NULL, NULL, NULL, NULL);
  PERFORM pg_temp.check((SELECT amount_paid FROM debts WHERE id = r.d4) = 1000000, 'setup: paid on the wrong one');

  PERFORM pg_temp.check((SELECT bool_and(note = 'Corrected') AND count(*) = 2 FROM public._kubwa_bhc_balance_20261208()), 'corrected');
  PERFORM pg_temp.check((SELECT outstanding_balance FROM customers WHERE id = r.hm) = 8490950, 'H-Medix keeps its payment');
  PERFORM pg_temp.check((SELECT outstanding_balance FROM customers WHERE id = r.bhc) = 5178727.98, 'BHC b/f + later');
  PERFORM pg_temp.check((SELECT amount_paid = 1000000 AND status = 'partial' FROM debts WHERE id = r.d3), 'payment on 9,490,950');
  PERFORM pg_temp.check((SELECT amount_paid = 0 AND status = 'unpaid' AND customer_id = r.bhc FROM debts WHERE id = r.d4), 'BHC debt unpaid');
  PERFORM pg_temp.check((SELECT count(*) FROM debt_payments WHERE debt_id = r.d3) = 1, 'settlement row moved');
  PERFORM pg_temp.check(pg_temp.agrees(r.hm) AND pg_temp.agrees(r.bhc), 'ledger, debts and balance agree');
END $$;

-- @@ Test 3: the ledger is still append-only afterwards
DO $$
BEGIN
  BEGIN
    UPDATE customer_account_transactions SET notes = 'x' WHERE idempotency_key = 'bbf-office-kubwa-20261028-4';
  EXCEPTION WHEN OTHERS THEN
    PERFORM pg_temp.check(SQLERRM LIKE '%append-only%', SQLERRM);
    RETURN;
  END;
  RAISE EXCEPTION 'ledger could be edited';
END $$;
