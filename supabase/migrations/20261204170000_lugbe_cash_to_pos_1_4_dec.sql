-- ============================================================================
-- Lugbe: money received 1-4 Dec 2026 recorded as Cash -> POS
-- ----------------------------------------------------------------------------
-- User (2026-12-04), on Finance Overview › Payment channels: "please move all
-- cash to POS and going forward record all mode of payment to their channel
-- of payment cards". Asked, they chose: Lugbe, 1-4 Dec only, money in only.
-- Changed from 'cash' to 'pos', Lugbe, dated 1-4 Dec 2026:
--   * payments_received   (sale payments, customer payments) -- the Cash card's
--                          "In" on Finance Overview, the cash ledger, receipts --
--                          with what correct_payment_method changes alongside:
--                          their debt settlements (debt_payments), their rows on
--                          the customer ledger, and the method shown on the
--                          invoice they paid (sales.payment_method);
--   * cash_transactions    receipts only (money in; payments out stay Cash);
--   * rep_remittances      (marketers' money handed in).
-- Not changed: money paid out (expenses, cash-book payments, refunds,
-- payroll) -- stays Cash, as chosen; Kubwa and Jos are not touched.
-- Going forward the Lugbe payment forms open with no method picked and won't
-- save until one is chosen (src/lib/payment-method-start.ts).
-- Audit-logged with the ids changed. Safe to run again (finds nothing left).
-- ============================================================================

DO $$
DECLARE
  v_f uuid := (SELECT id FROM factories WHERE code = 'lugbe');
  v_from constant date := DATE '2026-12-01';
  v_to constant date := DATE '2026-12-04';
  v_pay jsonb; v_sales jsonb; v_cash jsonb; v_rem jsonb;
  v_pay_n int; v_sales_n int; v_cash_n int; v_rem_n int;
  v_pay_sum numeric; v_cash_sum numeric; v_rem_sum numeric;
  r record;
  d record;
BEGIN
  IF v_f IS NULL THEN RAISE NOTICE 'Skipped: no Lugbe factory'; RETURN; END IF;

  -- Payments, the way correct_payment_method (20261202100000) changes one:
  -- the payment, the debt settlements it wrote, its ledger rows, and the
  -- method shown on its invoice.
  v_pay := '[]'; v_pay_n := 0; v_pay_sum := 0; v_sales := '[]'; v_sales_n := 0;
  FOR r IN
    SELECT * FROM payments_received
     WHERE factory_id = v_f AND payment_method = 'cash'
       AND status::text NOT IN ('reversed', 'rejected', 'cancelled')
       AND payment_date::date BETWEEN v_from AND v_to
     ORDER BY payment_date, created_at
     FOR UPDATE
  LOOP
    UPDATE payments_received SET payment_method = 'pos' WHERE id = r.id;
    FOR d IN
      SELECT debt_id, cash_paid FROM customer_account_transactions
       WHERE payment_id = r.id AND debt_id IS NOT NULL AND cash_paid > 0
    LOOP
      UPDATE debt_payments SET payment_method = 'pos'
       WHERE id = (SELECT id FROM debt_payments
                    WHERE debt_id = d.debt_id AND amount = d.cash_paid
                      AND payment_date = r.payment_date AND payment_method = 'cash'
                    ORDER BY created_at LIMIT 1);
    END LOOP;
    PERFORM set_config('app.correct_payment_method', 'on', true);
    UPDATE customer_account_transactions SET payment_method = 'pos'
     WHERE payment_id = r.id AND payment_method IS DISTINCT FROM 'pos';
    PERFORM set_config('app.correct_payment_method', 'off', true);
    IF r.sale_id IS NOT NULL THEN
      UPDATE sales s
         SET payment_method = (SELECT p.payment_method FROM payments_received p
                                WHERE p.sale_id = s.id
                                  AND p.status::text NOT IN ('reversed', 'rejected', 'cancelled')
                                ORDER BY p.amount DESC, p.created_at LIMIT 1)
       WHERE s.id = r.sale_id AND s.payment_method IS DISTINCT FROM 'pos';
      IF FOUND THEN v_sales := v_sales || to_jsonb(r.sale_id); v_sales_n := v_sales_n + 1; END IF;
    END IF;
    v_pay := v_pay || to_jsonb(r.id); v_pay_n := v_pay_n + 1; v_pay_sum := v_pay_sum + r.amount;
  END LOOP;

  WITH u AS (
    UPDATE cash_transactions SET payment_method = 'pos'
     WHERE factory_id = v_f AND payment_method = 'cash' AND transaction_type = 'receipt'
       AND transaction_date::date BETWEEN v_from AND v_to
    RETURNING id, amount)
  SELECT COALESCE(jsonb_agg(id), '[]'), count(*), COALESCE(sum(amount), 0) INTO v_cash, v_cash_n, v_cash_sum FROM u;

  WITH u AS (
    UPDATE rep_remittances SET payment_method = 'pos'
     WHERE factory_id = v_f AND payment_method = 'cash'
       AND remittance_date::date BETWEEN v_from AND v_to
    RETURNING id, amount)
  SELECT COALESCE(jsonb_agg(id), '[]'), count(*), COALESCE(sum(amount), 0) INTO v_rem, v_rem_n, v_rem_sum FROM u;

  IF v_pay_n + v_sales_n + v_cash_n + v_rem_n > 0 THEN
    INSERT INTO audit_logs(user_id, factory_id, action, entity, entity_id, old_value, new_value)
    VALUES (auth.uid(), v_f, 'correct_payment_method', 'payments_received,sales,cash_transactions,rep_remittances',
            'LUGBE-CASH-TO-POS-2026-12-01..04',
            jsonb_build_object('payment_method', 'cash'),
            jsonb_build_object('payment_method', 'pos',
                               'payments', v_pay, 'sales', v_sales, 'cash_book_receipts', v_cash,
                               'remittances', v_rem,
                               'reason', 'Money received 1-4 Dec recorded as Cash was POS (user, 2026-12-04)'));
  END IF;

  RAISE NOTICE 'Lugbe 1-4 Dec, Cash -> POS: % payment(s) N%, % sale(s), % cash-book receipt(s) N%, % remittance(s) N%',
    v_pay_n, v_pay_sum, v_sales_n, v_cash_n, v_cash_sum, v_rem_n, v_rem_sum;
END $$;

NOTIFY pgrst, 'reload schema';
