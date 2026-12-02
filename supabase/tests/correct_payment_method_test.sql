-- ============================================================================
-- Acceptance tests: correct_payment_method / jos_correct_payment_method
-- (20261202100000_correct_payment_method.sql)
-- A customer owes 10,000 on one invoice; the accountant records 6,000 as
-- cash, but it came by transfer. Changing the method fixes the payment, its
-- ledger row, its debt settlement and the invoice -- amounts untouched.
-- ============================================================================

INSERT INTO auth.users(id, email) VALUES
  ('cf000000-0000-0000-0000-0000000000a1', 'acct@cpm'),
  ('cf000000-0000-0000-0000-0000000000a2', 'prod@cpm'),
  ('cf000000-0000-0000-0000-0000000000a3', 'admin@cpm');
DELETE FROM user_roles WHERE user_id IN ('cf000000-0000-0000-0000-0000000000a1', 'cf000000-0000-0000-0000-0000000000a2', 'cf000000-0000-0000-0000-0000000000a3');
INSERT INTO user_roles(user_id, role, factory_id)
SELECT v.u::uuid, v.r, f.id FROM factories f,
  (VALUES ('cf000000-0000-0000-0000-0000000000a1', 'accountant'),
          ('cf000000-0000-0000-0000-0000000000a2', 'production')) v(u, r)
 WHERE f.code = 'water';
INSERT INTO user_roles(user_id, role, factory_id) VALUES ('cf000000-0000-0000-0000-0000000000a3', 'super_admin', NULL);
INSERT INTO customers(id, factory_id, name, registered, outstanding_balance)
SELECT 'cf000000-0000-0000-0000-000000000001', id, 'CPM Store', true, 10000 FROM factories WHERE code = 'water';
INSERT INTO sales(id, factory_id, invoice_number, sale_date, customer_id, customer_name, subtotal, grand_total,
                  amount_paid, balance, status, payment_method)
SELECT 'cf000000-0000-0000-0000-000000000011', id, 'CPM-1', '2026-12-01', 'cf000000-0000-0000-0000-000000000001',
       'CPM Store', 10000, 10000, 0, 10000, 'posted', 'cash' FROM factories WHERE code = 'water';
INSERT INTO debts(id, factory_id, customer_id, sale_id, total_amount, amount_paid, outstanding, status)
SELECT 'cf000000-0000-0000-0000-000000000021', id, 'cf000000-0000-0000-0000-000000000001',
       'cf000000-0000-0000-0000-000000000011', 10000, 0, 10000, 'unpaid' FROM factories WHERE code = 'water';
SELECT public._customer_ledger_post(
  (SELECT id FROM factories WHERE code = 'water'), 'cf000000-0000-0000-0000-000000000001', 'SALE', 'sale',
  'cf000000-0000-0000-0000-000000000011', 'cf000000-0000-0000-0000-000000000011', NULL,
  'cf000000-0000-0000-0000-000000000021', 10000, 0, 0, 0, 10000, NULL, 'Sale CPM-1', NULL, NULL, NULL, NULL);
INSERT INTO payments_received(id, factory_id, receipt_number, customer_id, sale_id, amount, payment_method, payment_date)
SELECT 'cf000000-0000-0000-0000-000000000031', id, 'RCP-CPM-1', 'cf000000-0000-0000-0000-000000000001',
       'cf000000-0000-0000-0000-000000000011', 6000, 'cash', '2026-12-02' FROM factories WHERE code = 'water';
SELECT public._customer_receive_money(
  (SELECT id FROM factories WHERE code = 'water'), 'cf000000-0000-0000-0000-000000000001', 6000, 'cash', '2026-12-02',
  NULL, NULL, 'cf000000-0000-0000-0000-000000000031', 'RCP-CPM-1', 'cf000000-0000-0000-0000-000000000021', 'payment', NULL);

CREATE OR REPLACE FUNCTION pg_temp.check(p_ok boolean, p_msg text) RETURNS void LANGUAGE plpgsql AS $$
BEGIN IF p_ok IS NOT TRUE THEN RAISE EXCEPTION 'ASSERTION FAILED: %', p_msg; END IF; END;
$$;
CREATE OR REPLACE FUNCTION pg_temp.fails(p_sql text, p_like text) RETURNS boolean LANGUAGE plpgsql AS $$
BEGIN
  EXECUTE p_sql;
  RETURN false;
EXCEPTION WHEN OTHERS THEN
  IF SQLERRM NOT LIKE p_like THEN RAISE NOTICE 'unexpected error: %', SQLERRM; RETURN false; END IF;
  RETURN true;
END;
$$;

-- @@ Test 1: production cannot change it; same method is refused
DO $$
BEGIN
  PERFORM set_config('test.uid', 'cf000000-0000-0000-0000-0000000000a2', false);
  PERFORM pg_temp.check(pg_temp.fails(
    $q$SELECT public.correct_payment_method('cf000000-0000-0000-0000-000000000031', 'transfer')$q$, '%Insufficient%'), 'production refused');
  PERFORM set_config('test.uid', 'cf000000-0000-0000-0000-0000000000a1', false);
  PERFORM pg_temp.check(pg_temp.fails(
    $q$SELECT public.correct_payment_method('cf000000-0000-0000-0000-000000000031', 'cash')$q$, '%already%'), 'same method refused');
  PERFORM pg_temp.check(pg_temp.fails(
    $q$SELECT public.correct_payment_method('cf000000-0000-0000-0000-000000000031', 'credit')$q$, '%Choose%'), 'credit refused');
END $$;

-- @@ Test 2: cash -> transfer on payment, ledger, debt payment and invoice
DO $$
DECLARE n int; s record; d record;
BEGIN
  PERFORM set_config('test.uid', 'cf000000-0000-0000-0000-0000000000a1', false);
  PERFORM public.correct_payment_method('cf000000-0000-0000-0000-000000000031', 'transfer', 'paid by transfer');
  PERFORM pg_temp.check((SELECT payment_method FROM payments_received WHERE id = 'cf000000-0000-0000-0000-000000000031') = 'transfer', 'payment');
  SELECT count(*) INTO n FROM customer_account_transactions
   WHERE payment_id = 'cf000000-0000-0000-0000-000000000031' AND payment_method <> 'transfer';
  PERFORM pg_temp.check(n = 0, 'ledger rows still cash: ' || n);
  PERFORM pg_temp.check((SELECT count(*) FROM customer_account_transactions
                          WHERE payment_id = 'cf000000-0000-0000-0000-000000000031') = 1, 'one ledger row');
  PERFORM pg_temp.check((SELECT payment_method FROM debt_payments WHERE debt_id = 'cf000000-0000-0000-0000-000000000021') = 'transfer', 'debt payment');
  SELECT * INTO s FROM sales WHERE id = 'cf000000-0000-0000-0000-000000000011';
  PERFORM pg_temp.check(s.payment_method = 'transfer' AND s.amount_paid = 6000 AND s.balance = 4000, 'sale: ' || row_to_json(s)::text);
  SELECT * INTO d FROM debts WHERE id = 'cf000000-0000-0000-0000-000000000021';
  PERFORM pg_temp.check(d.outstanding = 4000, 'debt unchanged');
  PERFORM pg_temp.check(EXISTS (SELECT 1 FROM audit_logs WHERE action = 'payment_method_corrected'
                                  AND entity_id = 'cf000000-0000-0000-0000-000000000031'
                                  AND old_value->>'payment_method' = 'cash' AND new_value->>'reason' = 'paid by transfer'), 'audit');
END $$;

-- @@ Test 3: the ledger stays append-only outside the correction
DO $$
BEGIN
  PERFORM pg_temp.check(pg_temp.fails(
    $q$UPDATE customer_account_transactions SET payment_method = 'cash' WHERE payment_id = 'cf000000-0000-0000-0000-000000000031'$q$,
    '%append-only%'), 'direct method update refused');
  PERFORM set_config('app.correct_payment_method', 'on', false);
  PERFORM pg_temp.check(pg_temp.fails(
    $q$UPDATE customer_account_transactions SET amount = 1 WHERE payment_id = 'cf000000-0000-0000-0000-000000000031'$q$,
    '%append-only%'), 'amount change refused even with the flag');
  PERFORM set_config('app.correct_payment_method', 'off', false);
END $$;

-- @@ Test 4: Jos -- method and cash -> bank, the cash book moves
DO $$
DECLARE f uuid := public.jos_factory_id(); v_pay uuid := gen_random_uuid(); p record; cash numeric; bank numeric;
BEGIN
  INSERT INTO jos_payments(id, factory_id, ref, payment_date, payer_name, amount, method, account)
  VALUES (v_pay, f, 'JPAY-CPM', '2026-12-02', 'Walk-in', 5000, 'cash', 'cash');
  PERFORM public.jos_cash(f, 'JPAY-CPM', '2026-12-02', 'cash', 5000, 'payment', v_pay, 'Payment');
  PERFORM set_config('test.uid', 'cf000000-0000-0000-0000-0000000000a1', false);
  PERFORM pg_temp.check(pg_temp.fails(format('SELECT public.jos_correct_payment_method(%L, %L, %L)', v_pay, 'transfer', 'bank'), '%'),
                        'Kubwa accountant locked out of Jos');
  PERFORM set_config('test.uid', 'cf000000-0000-0000-0000-0000000000a3', false);
  PERFORM public.jos_correct_payment_method(v_pay, 'transfer', 'bank', 'was a transfer');
  SELECT * INTO p FROM jos_payments WHERE id = v_pay;
  PERFORM pg_temp.check(p.method = 'transfer' AND p.account = 'bank' AND p.amount = 5000, 'jos payment: ' || row_to_json(p)::text);
  SELECT COALESCE(SUM(amount) FILTER (WHERE account = 'cash'), 0), COALESCE(SUM(amount) FILTER (WHERE account = 'bank'), 0)
    INTO cash, bank FROM jos_cash_book WHERE source_id = v_pay;
  PERFORM pg_temp.check(cash = 0 AND bank = 5000, format('cash book cash %s bank %s', cash, bank));
  PERFORM pg_temp.check(pg_temp.fails(format('SELECT public.jos_correct_payment_method(%L, %L, %L)', v_pay, 'transfer', 'bank'), '%Nothing%'),
                        'no-op refused');
  -- Method only (transfer -> POS), same bank account: no cash book entry.
  PERFORM public.jos_correct_payment_method(v_pay, 'pos', 'bank');
  PERFORM pg_temp.check((SELECT count(*) FROM jos_cash_book WHERE source_id = v_pay) = 3, 'no extra cash book rows');
  -- Leave Jos as empty as we found it (later test files count its money).
  DELETE FROM jos_cash_book WHERE source_id = v_pay;
  DELETE FROM jos_payments WHERE id = v_pay;
  DELETE FROM audit_logs WHERE entity_id = v_pay::text;
END $$;
