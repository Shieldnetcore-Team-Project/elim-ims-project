-- ============================================================================
-- Correct a payment recorded with the wrong figure (16 Dec 2026)
-- ----------------------------------------------------------------------------
-- User (2026-12-16), both factories: "instead of putting 5,500, you
-- mistakenly put 55,000. We should be able to make adjustment and corrections
-- in case of errors like that in recording payment for marketers and
-- distributors in accounting page". An over-entered payment also showed the
-- invoice as fully paid, so no discount could be given on it.
--
--   correct_payment(payment, amount, method, date, reason)
--     A customer's / distributor's / marketer customer's payment. The account
--     ends as if the right figure had been entered: too much comes off the
--     advance it left first, then off the last invoice it paid; if that
--     advance was already used on later supplies, those owe again. More than
--     was entered pays what is owed, the rest is advance. Amount 0 takes the
--     payment out altogether (entered twice, wrong customer): it stays on the
--     list as reversed.
--   correct_rep_remittance(remittance, amount, method, date, reason)
--     Cash a marketer handed in. Amount 0 removes it.
--
-- The same receipt number stays. The account's statement shows the right
-- figure only; the old figure, who changed it and why are in the audit trail.
-- Final at once, reason optional. Rights: as for recording (payments or debts
-- write; distribution post). The Retail Shop's closed days are refused.
-- No existing payment is changed by running this. Safe to run again.
-- Paste into the Supabase SQL Editor.
-- ============================================================================

-- The ledger stays append-only except from inside these two corrections.
CREATE OR REPLACE FUNCTION public._customer_ledger_immutable()
RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
  IF TG_OP = 'UPDATE'
     AND current_setting('app.correct_payment_method', true) = 'on'
     AND (to_jsonb(NEW) - 'payment_method') = (to_jsonb(OLD) - 'payment_method') THEN
    RETURN NEW;
  END IF;
  IF current_setting('app.correct_payment', true) = 'on' THEN
    IF TG_OP = 'DELETE' THEN RETURN OLD; END IF;
    RETURN NEW;
  END IF;
  RAISE EXCEPTION 'customer_account_transactions is append-only; post a compensating entry instead';
END;
$$;

-- Puts p_amount back as owed on an invoice, or on a balance b/f.
CREATE OR REPLACE FUNCTION public._owe_again(p_sale uuid, p_debt uuid, p_amount numeric)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE
  v_s sales%ROWTYPE;
  v_id uuid := p_debt;
BEGIN
  IF p_sale IS NOT NULL THEN
    SELECT * INTO v_s FROM sales WHERE id = p_sale;
    v_id := COALESCE(v_id, (SELECT id FROM debts WHERE sale_id = p_sale ORDER BY created_at DESC, id LIMIT 1));
  END IF;
  IF v_id IS NULL THEN
    INSERT INTO debts(factory_id, customer_id, sale_id, sales_rep_id, total_amount, amount_paid, outstanding, status, created_at)
    VALUES (v_s.factory_id, v_s.customer_id, p_sale, v_s.sales_rep_id, v_s.grand_total,
            GREATEST(v_s.grand_total - p_amount, 0), p_amount,
            CASE WHEN v_s.grand_total > p_amount THEN 'partial'::debt_status ELSE 'unpaid'::debt_status END, v_s.created_at)
    RETURNING id INTO v_id;
  ELSE
    UPDATE debts
       SET amount_paid = GREATEST(amount_paid - p_amount, 0),
           outstanding = outstanding + p_amount,
           status = CASE WHEN amount_paid - p_amount > 0 THEN 'partial'::debt_status ELSE 'unpaid'::debt_status END,
           updated_at = now()
     WHERE id = v_id;
  END IF;
  RETURN v_id;
END;
$$;
REVOKE ALL ON FUNCTION public._owe_again(uuid, uuid, numeric) FROM PUBLIC, anon, authenticated;

-- Money paid on an invoice that has since left it because goods came back:
-- moved = all of it, gone = the part that was cleared or refunded (Lugbe
-- distributor returns) and so is not on the customer's account any more.
CREATE OR REPLACE FUNCTION public._paid_then_returned(p_sale uuid, OUT moved numeric, OUT gone numeric)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public AS $$
  SELECT GREATEST(
           COALESCE((SELECT SUM(t.cash_paid) FROM customer_account_transactions t
                       JOIN payments_received p ON p.id = t.payment_id
                      WHERE t.sale_id = p_sale AND t.txn_type = 'DEBT_SETTLEMENT'
                        AND p.status::text NOT IN ('reversed', 'rejected', 'cancelled')), 0)
           + COALESCE((SELECT SUM(p.amount) FROM payments_received p
                        WHERE p.sale_id = p_sale AND p.at_point_of_sale
                          AND p.status::text NOT IN ('reversed', 'rejected', 'cancelled')), 0)
           - (SELECT s.amount_paid FROM sales s WHERE s.id = p_sale), 0),
         COALESCE((SELECT SUM(GREATEST(COALESCE(r.value, 0) - COALESCE(r.debt_reduced, 0) - COALESCE(r.credit_added, 0), 0))
                     FROM sales_returns r WHERE r.sale_id = p_sale AND r.status <> 'cancelled'), 0)
   WHERE EXISTS (SELECT 1 FROM sales_returns r WHERE r.sale_id = p_sale AND r.status <> 'cancelled')
$$;
REVOKE ALL ON FUNCTION public._paid_then_returned(uuid) FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION public.correct_payment(
  p_payment uuid, p_amount numeric, p_method text DEFAULT NULL, p_date date DEFAULT NULL, p_reason text DEFAULT NULL)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE
  v_uid uuid := auth.uid();
  v_pay payments_received%ROWTYPE;
  v_cust customers%ROWTYPE;
  v_s sales%ROWTYPE;
  v_debt debts%ROWTYPE;
  v_led customer_account_transactions%ROWTYPE;
  v_new numeric := round(p_amount, 2);
  v_old numeric;
  v_date date;
  v_method payment_method;
  v_reason text := NULLIF(btrim(COALESCE(p_reason, '')), '');
  v_on_ledger boolean;
  v_holder uuid;
  v_left numeric := 0;       -- still to come off this payment
  v_t numeric;
  v_room numeric;
  v_need numeric := 0;       -- to come off the customer's advance
  v_owed numeric := 0;       -- owed again
  v_led_c numeric := 0;      -- change made to the ledger's own lines
  v_led_d numeric := 0;
  v_claw numeric := 0;
  v_r record;
  v_target uuid;
  v_idem text;
  v_extra numeric;
  v_back record;
  v_moved numeric;
  v_gone numeric;
BEGIN
  IF NOT (public.has_permission(v_uid, 'payments'::module_key, 'write'::action_key)
       OR public.has_permission(v_uid, 'debts'::module_key, 'write'::action_key)) THEN
    RAISE EXCEPTION 'Insufficient permissions';
  END IF;
  IF v_new IS NULL OR v_new < 0 THEN RAISE EXCEPTION 'Enter the correct amount'; END IF;
  IF p_method IS NOT NULL AND p_method NOT IN ('cash', 'transfer', 'pos', 'card', 'cheque') THEN
    RAISE EXCEPTION 'Choose cash, transfer, POS, card or cheque';
  END IF;

  SELECT * INTO v_pay FROM payments_received WHERE id = p_payment;
  IF NOT FOUND THEN RAISE EXCEPTION 'Payment not found'; END IF;
  IF NOT public._works_in_factory(v_uid, v_pay.factory_id) THEN RAISE EXCEPTION 'Insufficient permissions'; END IF;
  -- Lock order: customer first, as payments and sales do.
  IF v_pay.customer_id IS NOT NULL THEN
    SELECT * INTO v_cust FROM customers WHERE id = v_pay.customer_id FOR UPDATE;
  END IF;
  SELECT * INTO v_pay FROM payments_received WHERE id = p_payment FOR UPDATE;
  IF v_pay.status::text IN ('reversed', 'rejected', 'cancelled') THEN
    RAISE EXCEPTION 'Payment % is already %', v_pay.receipt_number, v_pay.status;
  END IF;
  v_old := v_pay.amount;
  v_date := COALESCE(p_date, v_pay.payment_date);
  v_method := COALESCE(p_method::payment_method, v_pay.payment_method);
  IF v_date > public._lagos_today() THEN RAISE EXCEPTION 'A payment can''t be dated in the future'; END IF;
  IF v_new = v_old AND v_date = v_pay.payment_date AND v_method = v_pay.payment_method THEN
    RAISE EXCEPTION 'Nothing was changed on %', v_pay.receipt_number;
  END IF;
  IF v_pay.sale_id IS NOT NULL THEN
    SELECT * INTO v_s FROM sales WHERE id = v_pay.sale_id FOR UPDATE;
  END IF;

  -- Money the Retail Shop has already handed over with its day.
  v_holder := CASE WHEN v_pay.at_point_of_sale THEN v_s.sales_rep_id ELSE v_pay.collected_by_rep END;
  IF v_holder IS NOT NULL AND EXISTS (
       SELECT 1 FROM outlet_day_reconciliations
        WHERE sales_rep_id = v_holder AND status IN ('submitted', 'confirmed')
          AND close_date IN (CASE WHEN v_pay.at_point_of_sale THEN v_s.sale_date ELSE v_pay.payment_date END, v_date)) THEN
    RAISE EXCEPTION 'The shop''s day is already closed with Accounts -- query it back before correcting %', v_pay.receipt_number;
  END IF;

  -- The method: every row that copied it.
  IF v_method <> v_pay.payment_method THEN
    PERFORM public.correct_payment_method(p_payment, v_method::text, v_reason);
  END IF;
  -- The date, on the payment and on what it settled.
  IF v_date <> v_pay.payment_date THEN
    FOR v_r IN SELECT debt_id, cash_paid FROM customer_account_transactions
                WHERE payment_id = p_payment AND txn_type = 'DEBT_SETTLEMENT' AND debt_id IS NOT NULL LOOP
      UPDATE debt_payments SET payment_date = v_date
       WHERE id = (SELECT id FROM debt_payments WHERE debt_id = v_r.debt_id AND amount = v_r.cash_paid
                      AND payment_date = v_pay.payment_date AND payment_method = v_method ORDER BY created_at LIMIT 1);
    END LOOP;
    UPDATE payments_received SET payment_date = v_date WHERE id = p_payment;
  END IF;

  v_on_ledger := EXISTS (SELECT 1 FROM customer_account_transactions
                          WHERE payment_id = p_payment
                            AND txn_type IN ('DEBT_SETTLEMENT', 'ADVANCE_PAYMENT', 'CUSTOMER_PAYMENT'));
  IF v_new <> v_old AND NOT v_on_ledger AND v_pay.sale_id IS NULL THEN
    RAISE EXCEPTION '% was recorded before customer accounts were kept -- reverse it in the Cash Ledger instead', v_pay.receipt_number;
  END IF;

  PERFORM set_config('app.correct_payment', 'on', true);

  IF v_new <> v_old AND v_on_ledger THEN
    -- ---- A payment on the account ----
    -- Less than entered: the difference comes off. More: it is taken out and
    -- paid in again at the right figure.
    v_left := CASE WHEN v_new < v_old THEN v_old - v_new ELSE v_old END;
    v_target := COALESCE((SELECT d.id FROM debts d WHERE d.sale_id = v_pay.sale_id ORDER BY d.created_at DESC LIMIT 1),
                         (SELECT t.debt_id FROM customer_account_transactions t
                           WHERE t.payment_id = p_payment AND t.txn_type = 'DEBT_SETTLEMENT' ORDER BY t.seq LIMIT 1));
    v_idem := (SELECT t.idempotency_key FROM customer_account_transactions t
                WHERE t.payment_id = p_payment AND t.idempotency_key IS NOT NULL ORDER BY t.seq LIMIT 1);

    FOR v_led IN
      SELECT * FROM customer_account_transactions
       WHERE payment_id = p_payment AND txn_type IN ('DEBT_SETTLEMENT', 'ADVANCE_PAYMENT', 'CUSTOMER_PAYMENT')
       ORDER BY (txn_type = 'DEBT_SETTLEMENT'), seq DESC
    LOOP
      EXIT WHEN v_left <= 0;
      IF v_led.txn_type <> 'DEBT_SETTLEMENT' THEN
        v_t := LEAST(v_left, v_led.credit_delta);
        CONTINUE WHEN v_t <= 0;
        v_need := v_need + v_t;
        v_led_c := v_led_c - v_t;
        UPDATE customer_account_transactions
           SET credit_delta = credit_delta - v_t, cash_paid = GREATEST(cash_paid - v_t, 0), amount = GREATEST(amount - v_t, 0)
         WHERE id = v_led.id;
      ELSE
        v_t := LEAST(v_left, v_led.cash_paid);
        CONTINUE WHEN v_t <= 0;
        SELECT * INTO v_debt FROM debts WHERE id = v_led.debt_id FOR UPDATE;
        IF FOUND THEN
          IF v_debt.writeoff_status::text = 'posted' THEN
            RAISE EXCEPTION 'The balance % paid towards was written off -- undo the write-off first', v_pay.receipt_number;
          END IF;
          -- First what left the invoice when goods were returned (it became
          -- advance, unless it was cleared), then what still stands on it.
          v_moved := 0;
          IF v_debt.sale_id IS NULL THEN
            v_room := LEAST(v_t, v_debt.amount_paid);
          ELSE
            SELECT * INTO v_back FROM public._paid_then_returned(v_debt.sale_id);
            v_moved := LEAST(v_t, COALESCE(v_back.moved, 0));
            v_gone := LEAST(v_moved, COALESCE(v_back.gone, 0));
            v_room := LEAST(v_t - v_moved, (SELECT GREATEST(amount_paid, 0) FROM sales WHERE id = v_debt.sale_id));
            v_need := v_need - v_gone;
            UPDATE sales SET amount_paid = amount_paid - v_room, balance = balance + v_room WHERE id = v_debt.sale_id;
          END IF;
          IF v_room > 0 THEN PERFORM public._owe_again(v_debt.sale_id, v_debt.id, v_room); END IF;
          v_owed := v_owed + v_room;
          v_need := v_need + v_t - v_room;
        ELSIF v_led.sale_id IS NOT DISTINCT FROM v_pay.sale_id THEN
          -- That posting was corrected / cancelled: the payment went to advance.
          v_need := v_need + v_t;
        END IF;
        v_r := NULL;
        SELECT id INTO v_r FROM debt_payments
         WHERE debt_id = v_led.debt_id AND amount = v_led.cash_paid
           AND payment_date = v_date AND payment_method = v_method
         ORDER BY created_at LIMIT 1;
        IF FOUND THEN
          IF v_led.cash_paid - v_t <= 0 THEN DELETE FROM debt_payments WHERE id = v_r.id;
          ELSE UPDATE debt_payments SET amount = amount - v_t WHERE id = v_r.id; END IF;
        END IF;
        v_room := LEAST(v_t, GREATEST(-v_led.debt_delta, 0));
        v_led_d := v_led_d + v_room;
        UPDATE customer_account_transactions
           SET debt_delta = debt_delta + v_room, cash_paid = cash_paid - v_t, amount = GREATEST(amount - v_t, 0)
         WHERE id = v_led.id;
      END IF;
      v_left := v_left - v_t;
    END LOOP;
    DELETE FROM customer_account_transactions
     WHERE payment_id = p_payment AND txn_type IN ('DEBT_SETTLEMENT', 'ADVANCE_PAYMENT', 'CUSTOMER_PAYMENT')
       AND cash_paid = 0 AND credit_delta = 0 AND debt_delta = 0;

  ELSIF v_new <> v_old THEN
    -- ---- Paid with the sale itself (or on a walk-in's invoice) ----
    IF v_s.status <> 'posted' OR v_s.deleted_at IS NOT NULL THEN
      RAISE EXCEPTION 'The invoice % was paid on is no longer posted', v_pay.receipt_number;
    END IF;
    SELECT * INTO v_debt FROM debts WHERE sale_id = v_s.id ORDER BY created_at DESC, id LIMIT 1 FOR UPDATE;
    IF v_debt.writeoff_status::text = 'posted' THEN
      RAISE EXCEPTION 'The balance of % was written off -- undo the write-off first', v_s.invoice_number;
    END IF;
    IF v_new < v_old THEN
      v_left := v_old - v_new;
      -- What was over the invoice went to advance; then the invoice itself.
      v_t := LEAST(v_left, GREATEST(v_s.amount_paid - v_s.grand_total, 0));
      v_need := v_t;
      SELECT * INTO v_back FROM public._paid_then_returned(v_s.id);
      v_moved := LEAST(v_left - v_t, COALESCE(v_back.moved, 0));
      v_gone := LEAST(v_moved, COALESCE(v_back.gone, 0));
      v_room := LEAST(v_left - v_t - v_moved, GREATEST(v_s.amount_paid - v_t, 0));
      v_need := v_need + (v_left - v_t - v_room) - v_gone;
      v_owed := v_room;
      UPDATE sales SET amount_paid = amount_paid - v_t - v_room, balance = balance + v_room WHERE id = v_s.id;
      IF v_room > 0 THEN PERFORM public._owe_again(v_s.id, v_debt.id, v_room); END IF;
    ELSE
      v_extra := v_new - v_old;
      v_room := LEAST(v_extra, GREATEST(v_s.balance, 0));
      IF v_pay.customer_id IS NULL AND v_extra > v_room THEN
        RAISE EXCEPTION '% is more than % comes to', v_new, v_s.invoice_number;
      END IF;
      v_owed := -v_room;
      v_need := -(v_extra - v_room);
      UPDATE sales SET amount_paid = amount_paid + v_extra, balance = balance - v_room WHERE id = v_s.id;
      UPDATE debts SET amount_paid = amount_paid + v_room, outstanding = outstanding - v_room,
             status = CASE WHEN outstanding - v_room <= 0 THEN 'paid'::debt_status ELSE 'partial'::debt_status END,
             updated_at = now()
       WHERE id = v_debt.id;
    END IF;
    IF v_pay.at_point_of_sale THEN
      UPDATE debts SET initial_amount_paid = GREATEST(COALESCE(initial_amount_paid, 0) - v_owed, 0)
       WHERE id = v_debt.id;
    ELSE
      v_r := NULL;
      SELECT id INTO v_r FROM debt_payments
       WHERE debt_id = v_debt.id AND amount = v_old AND payment_method = v_method ORDER BY created_at LIMIT 1;
      IF FOUND THEN
        IF v_new = 0 THEN DELETE FROM debt_payments WHERE id = v_r.id;
        ELSE UPDATE debt_payments SET amount = v_new, payment_date = v_date WHERE id = v_r.id; END IF;
      END IF;
    END IF;
    IF v_pay.customer_id IS NULL AND v_need > 0 THEN
      RAISE EXCEPTION 'Part of % is no longer on % (goods were returned)', v_pay.receipt_number, v_s.invoice_number;
    END IF;
    -- The sale's own line on the account carries what was paid with it.
    SELECT * INTO v_led FROM customer_account_transactions
     WHERE sale_id = v_s.id AND txn_type = 'SALE' ORDER BY seq LIMIT 1;
    IF FOUND AND v_led.debt_delta + v_owed >= 0 THEN
      UPDATE customer_account_transactions
         SET cash_paid = GREATEST(cash_paid + v_new - v_old, 0), debt_delta = debt_delta + v_owed
       WHERE id = v_led.id;
      v_led_d := v_owed;
    END IF;
  END IF;

  IF v_new <> v_old AND v_pay.customer_id IS NOT NULL THEN
    -- The advance it left was used on later supplies: newest first, they owe again.
    v_left := GREATEST(v_need - v_cust.credit_balance, 0);
    FOR v_r IN
      SELECT * FROM (
        SELECT s.id AS sale_id, NULL::uuid AS debt_id, s.credit_applied AS used, s.sale_date AS d, s.created_at AS at,
               s.invoice_number AS ref
          FROM sales s
         WHERE s.customer_id = v_pay.customer_id AND s.status = 'posted' AND s.deleted_at IS NULL AND s.credit_applied > 0
        UNION ALL
        SELECT NULL, d.id,
               LEAST(d.amount_paid, (SELECT COALESCE(SUM(CASE WHEN t.txn_type = 'ADVANCE_APPLIED' THEN t.advance_used
                                                              ELSE -t.credit_delta END), 0)
                                       FROM customer_account_transactions t
                                      WHERE t.debt_id = d.id AND t.sale_id IS NULL
                                        AND (t.txn_type = 'ADVANCE_APPLIED'
                                             OR (t.txn_type = 'ADVANCE_RESTORED' AND t.reference_type = 'payment_correction')))),
               DATE '1900-01-01', d.created_at, 'balance brought forward'
          FROM debts d WHERE d.customer_id = v_pay.customer_id AND d.sale_id IS NULL
      ) x WHERE x.used > 0 ORDER BY x.d DESC, x.at DESC
    LOOP
      EXIT WHEN v_left <= 0;
      v_t := LEAST(v_left, v_r.used);
      IF v_r.sale_id IS NOT NULL THEN
        UPDATE sales SET credit_applied = credit_applied - v_t, balance = balance + v_t WHERE id = v_r.sale_id;
      END IF;
      PERFORM public._customer_ledger_post(
        v_pay.factory_id, v_pay.customer_id, 'ADVANCE_RESTORED', 'payment_correction', gen_random_uuid(),
        v_r.sale_id, NULL, public._owe_again(v_r.sale_id, v_r.debt_id, v_t),
        0, 0, 0, v_t, v_t, NULL, 'Advance taken back from ' || v_r.ref, 'Payment ' || v_pay.receipt_number || ' corrected',
        NULL, NULL, v_uid);
      v_left := v_left - v_t;
      v_claw := v_claw + v_t;
    END LOOP;
    IF v_left > 0 THEN
      RAISE EXCEPTION '% of this payment can''t be traced on the account any more, so it can''t be corrected here', v_left;
    END IF;
    UPDATE customers
       SET credit_balance = credit_balance + v_claw - v_need,
           outstanding_balance = GREATEST(outstanding_balance + v_owed + v_claw, 0),
           updated_at = now()
     WHERE id = v_pay.customer_id;

    -- Running balances on the ledger, worked out again back from today's.
    WITH x AS (
      SELECT id, SUM(credit_delta) OVER w AS c, SUM(debt_delta) OVER w AS d,
             SUM(credit_delta) OVER () AS ct, SUM(debt_delta) OVER () AS dt
        FROM customer_account_transactions WHERE customer_id = v_pay.customer_id
      WINDOW w AS (ORDER BY seq)
    )
    UPDATE customer_account_transactions t
       SET credit_after = GREATEST(v_cust.credit_balance + v_claw + v_led_c - (x.ct - x.c), 0),
           debt_after = GREATEST(v_cust.outstanding_balance + v_claw + v_led_d - (x.dt - x.d), 0)
      FROM x WHERE x.id = t.id;
    -- Whatever the lines above don't explain (e.g. part had become advance
    -- through a return).
    IF v_owed - v_led_d <> 0 OR -v_need - v_led_c <> 0 THEN
      PERFORM public._customer_ledger_post(
        v_pay.factory_id, v_pay.customer_id,
        CASE WHEN v_owed - v_led_d - (-v_need - v_led_c) >= 0 THEN 'DEBIT_ADJUSTMENT' ELSE 'CREDIT_ADJUSTMENT' END,
        'payment_correction', gen_random_uuid(), v_pay.sale_id, NULL, NULL,
        0, 0, 0, -v_need - v_led_c, v_owed - v_led_d, NULL,
        'Payment ' || v_pay.receipt_number || ' corrected', v_reason, NULL, NULL, v_uid);
    END IF;
  END IF;
  PERFORM set_config('app.correct_payment', 'off', true);

  IF v_new = 0 THEN
    UPDATE payments_received
       SET status = 'reversed', reviewed_by = v_uid, reviewed_at = now(), review_note = COALESCE(v_reason, 'Recorded by mistake')
     WHERE id = p_payment;
  ELSIF v_new <> v_old THEN
    UPDATE payments_received SET amount = v_new WHERE id = p_payment;
    IF v_on_ledger AND v_new > v_old THEN
      PERFORM public._customer_receive_money(v_pay.factory_id, v_pay.customer_id, v_new, v_method, v_date, v_uid,
        v_pay.remarks, p_payment, v_pay.receipt_number, v_target, 'payment', v_idem);
    END IF;
  END IF;

  INSERT INTO audit_logs(user_id, factory_id, action, entity, entity_id, old_value, new_value)
  VALUES (v_uid, v_pay.factory_id, CASE WHEN v_new = 0 THEN 'payment_removed' ELSE 'payment_corrected' END,
          'payments_received', p_payment::text,
          jsonb_build_object('amount', v_old, 'payment_method', v_pay.payment_method, 'payment_date', v_pay.payment_date,
                             'advance', v_cust.credit_balance, 'owed', v_cust.outstanding_balance),
          jsonb_build_object('amount', v_new, 'payment_method', v_method, 'payment_date', v_date,
                             'receipt_number', v_pay.receipt_number, 'customer', v_cust.name, 'reason', v_reason,
                             'advance_taken_back_from_supplies', v_claw));

  SELECT * INTO v_cust FROM customers WHERE id = v_pay.customer_id;
  RETURN jsonb_build_object('receipt_number', v_pay.receipt_number, 'old_amount', v_old, 'amount', v_new,
                            'advance', v_cust.credit_balance, 'owed', v_cust.outstanding_balance);
END;
$$;
REVOKE ALL ON FUNCTION public.correct_payment(uuid, numeric, text, date, text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.correct_payment(uuid, numeric, text, date, text) TO authenticated;

-- ============ Marketers' remittances ============
CREATE OR REPLACE FUNCTION public.correct_rep_remittance(
  p_id uuid, p_amount numeric, p_method text DEFAULT NULL, p_date date DEFAULT NULL, p_reason text DEFAULT NULL)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE
  v_uid uuid := auth.uid();
  v_row rep_remittances%ROWTYPE;
  v_new numeric := round(p_amount, 2);
  v_date date;
  v_method payment_method;
  v_rep text;
BEGIN
  IF NOT public.has_permission(v_uid, 'distribution'::module_key, 'post'::action_key) THEN
    RAISE EXCEPTION 'Insufficient permissions';
  END IF;
  IF v_new IS NULL OR v_new < 0 THEN RAISE EXCEPTION 'Enter the correct amount'; END IF;
  IF p_method IS NOT NULL AND p_method NOT IN ('cash', 'transfer', 'pos', 'card', 'cheque') THEN
    RAISE EXCEPTION 'Choose cash, transfer, POS, card or cheque';
  END IF;
  SELECT * INTO v_row FROM rep_remittances WHERE id = p_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Remittance not found'; END IF;
  IF NOT public._works_in_factory(v_uid, v_row.factory_id) THEN RAISE EXCEPTION 'Insufficient permissions'; END IF;
  IF EXISTS (SELECT 1 FROM outlet_day_reconciliations WHERE p_id = ANY (remittance_ids)) THEN
    RAISE EXCEPTION '% came from the shop''s day close -- it is corrected there', v_row.remittance_number;
  END IF;
  v_date := COALESCE(p_date, v_row.remittance_date);
  v_method := COALESCE(p_method::payment_method, v_row.payment_method);
  IF v_date > public._lagos_today() THEN RAISE EXCEPTION 'A remittance can''t be dated in the future'; END IF;
  IF v_new = v_row.amount AND v_date = v_row.remittance_date AND v_method = v_row.payment_method THEN
    RAISE EXCEPTION 'Nothing was changed on %', v_row.remittance_number;
  END IF;
  v_rep := (SELECT full_name FROM sales_reps WHERE id = v_row.sales_rep_id);

  IF v_new = 0 THEN
    DELETE FROM rep_remittances WHERE id = p_id;
  ELSE
    UPDATE rep_remittances SET amount = v_new, payment_method = v_method, remittance_date = v_date WHERE id = p_id;
  END IF;
  INSERT INTO audit_logs(user_id, factory_id, action, entity, entity_id, old_value, new_value)
  VALUES (v_uid, v_row.factory_id, CASE WHEN v_new = 0 THEN 'remittance_removed' ELSE 'remittance_corrected' END,
          'rep_remittances', p_id::text, to_jsonb(v_row),
          jsonb_build_object('remittance_number', v_row.remittance_number, 'marketer', v_rep, 'amount', v_new,
                             'payment_method', v_method, 'remittance_date', v_date,
                             'reason', NULLIF(btrim(COALESCE(p_reason, '')), '')));
  RETURN jsonb_build_object('remittance_number', v_row.remittance_number, 'old_amount', v_row.amount, 'amount', v_new);
END;
$$;
REVOKE ALL ON FUNCTION public.correct_rep_remittance(uuid, numeric, text, date, text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.correct_rep_remittance(uuid, numeric, text, date, text) TO authenticated;

NOTIFY pgrst, 'reload schema';
