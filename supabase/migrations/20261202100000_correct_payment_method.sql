-- ============================================================================
-- correct_payment_method: fix the method on a payment already recorded
-- ----------------------------------------------------------------------------
-- User rule (2026-12-02): the accountant sometimes records a payment with the
-- wrong mode (Cash instead of Transfer, ...). From the customer view on the
-- Accountant page they can change it. Final at once, no approval, a reason is
-- optional, and the change is kept in the audit trail.
--
-- The amount, date and allocation do NOT change -- only the method, on every
-- row that copied it:
--   payments_received              the payment itself (cash-ups, reports)
--   customer_account_transactions  the ledger rows posted for this payment
--                                   (append-only: the guard now lets ONLY the
--                                   payment_method column change, and only
--                                   from inside this function)
--   debt_payments                  the settlement rows the payment wrote on
--                                   each debt (matched by debt, amount, date
--                                   and the old method)
--   sales.payment_method           display column: the method of the largest
--                                   live payment on that invoice
-- Same rights as recording a payment (payments or debts write).
--
-- Jos keeps its own payments (jos_payments): jos_correct_payment_method
-- changes the method there and, when the money went into the other account
-- (cash <-> bank), moves it in jos_cash_book with two balancing entries on
-- the payment date (nothing deleted). Jos Accounting posting rights.
-- ============================================================================

CREATE OR REPLACE FUNCTION public._customer_ledger_immutable()
RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
  IF TG_OP = 'UPDATE'
     AND current_setting('app.correct_payment_method', true) = 'on'
     AND (to_jsonb(NEW) - 'payment_method') = (to_jsonb(OLD) - 'payment_method') THEN
    RETURN NEW;
  END IF;
  RAISE EXCEPTION 'customer_account_transactions is append-only; post a compensating entry instead';
END;
$$;

CREATE OR REPLACE FUNCTION public.correct_payment_method(p_payment uuid, p_method text, p_reason text DEFAULT NULL)
RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE
  v_uid uuid := auth.uid();
  v_pay payments_received%ROWTYPE;
  v_new payment_method;
  v_old payment_method;
  v_reason text := NULLIF(btrim(COALESCE(p_reason, '')), '');
  v_ledger int := 0;
  v_debt_rows int := 0;
  v_n int;
  r record;
BEGIN
  IF NOT (public.has_permission(v_uid, 'payments'::module_key, 'write'::action_key)
       OR public.has_permission(v_uid, 'debts'::module_key, 'write'::action_key)) THEN
    RAISE EXCEPTION 'Insufficient permissions';
  END IF;
  IF p_method IS NULL OR p_method NOT IN ('cash', 'transfer', 'pos', 'card', 'cheque') THEN
    RAISE EXCEPTION 'Choose cash, transfer, POS, card or cheque';
  END IF;
  v_new := p_method::payment_method;

  SELECT * INTO v_pay FROM payments_received WHERE id = p_payment FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Payment not found'; END IF;
  IF NOT public._works_in_factory(v_uid, v_pay.factory_id) THEN RAISE EXCEPTION 'Insufficient permissions'; END IF;
  IF v_pay.status::text IN ('reversed', 'rejected', 'cancelled') THEN
    RAISE EXCEPTION 'Payment % is %; its method cannot be changed', v_pay.receipt_number, v_pay.status;
  END IF;
  v_old := v_pay.payment_method;
  IF v_old = v_new THEN
    RAISE EXCEPTION 'Payment % is already %', v_pay.receipt_number, v_new;
  END IF;

  UPDATE payments_received SET payment_method = v_new WHERE id = p_payment;

  -- Debt settlements written by this payment (one per debt it paid).
  FOR r IN
    SELECT debt_id, cash_paid FROM customer_account_transactions
     WHERE payment_id = p_payment AND debt_id IS NOT NULL AND cash_paid > 0
  LOOP
    UPDATE debt_payments SET payment_method = v_new
     WHERE id = (SELECT id FROM debt_payments
                  WHERE debt_id = r.debt_id AND amount = r.cash_paid
                    AND payment_date = v_pay.payment_date AND payment_method = v_old
                  ORDER BY created_at LIMIT 1);
    GET DIAGNOSTICS v_n = ROW_COUNT;
    v_debt_rows := v_debt_rows + v_n;
  END LOOP;

  PERFORM set_config('app.correct_payment_method', 'on', true);
  UPDATE customer_account_transactions SET payment_method = v_new
   WHERE payment_id = p_payment AND payment_method IS DISTINCT FROM v_new;
  GET DIAGNOSTICS v_ledger = ROW_COUNT;
  PERFORM set_config('app.correct_payment_method', 'off', true);

  IF v_pay.sale_id IS NOT NULL THEN
    UPDATE sales s
       SET payment_method = (SELECT p.payment_method FROM payments_received p
                              WHERE p.sale_id = s.id
                                AND p.status::text NOT IN ('reversed', 'rejected', 'cancelled')
                              ORDER BY p.amount DESC, p.created_at LIMIT 1)
     WHERE s.id = v_pay.sale_id
       AND EXISTS (SELECT 1 FROM payments_received p WHERE p.sale_id = s.id);
  END IF;

  INSERT INTO audit_logs (user_id, factory_id, action, entity, entity_id, old_value, new_value)
  VALUES (v_uid, v_pay.factory_id, 'payment_method_corrected', 'payments_received', p_payment::text,
          jsonb_build_object('payment_method', v_old),
          jsonb_build_object('payment_method', v_new, 'receipt_number', v_pay.receipt_number,
                             'amount', v_pay.amount, 'payment_date', v_pay.payment_date,
                             'reason', v_reason, 'ledger_rows', v_ledger, 'debt_payment_rows', v_debt_rows));

  RETURN jsonb_build_object('payment_id', p_payment, 'receipt_number', v_pay.receipt_number,
                            'old_method', v_old, 'new_method', v_new);
END;
$$;

REVOKE ALL ON FUNCTION public.correct_payment_method(uuid, text, text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.correct_payment_method(uuid, text, text) TO authenticated;

-- ---------------------------------------------------------------- Jos
CREATE OR REPLACE FUNCTION public.jos_correct_payment_method(_id uuid, _method text, _account text, _reason text DEFAULT NULL)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE p jos_payments%ROWTYPE; v_reason text := NULLIF(btrim(COALESCE(_reason, '')), '');
BEGIN
  SELECT * INTO p FROM jos_payments WHERE id = _id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Payment not found'; END IF;
  PERFORM public.jos_require(p.factory_id, 'accounting', true);
  IF p.status = 'reversed' THEN RAISE EXCEPTION 'Payment % is reversed; its method cannot be changed', p.ref; END IF;
  IF _method NOT IN ('cash','transfer','pos','cheque') THEN RAISE EXCEPTION 'Unknown payment method %', _method; END IF;
  _account := COALESCE(NULLIF(_account, ''), p.account);
  IF _account NOT IN ('cash','bank') THEN RAISE EXCEPTION 'Account must be cash or bank'; END IF;
  IF _method = p.method AND _account = p.account THEN RAISE EXCEPTION 'Nothing to change on %', p.ref; END IF;

  UPDATE jos_payments SET method = _method, account = _account WHERE id = _id;
  IF _account <> p.account THEN
    PERFORM public.jos_cash(p.factory_id, p.ref, p.payment_date, p.account, -p.amount, 'payment_reversal', p.id,
      'Method corrected: moved to ' || _account);
    PERFORM public.jos_cash(p.factory_id, p.ref, p.payment_date, _account, p.amount, 'payment', p.id,
      'Method corrected: from ' || p.account || ' (' || p.payer_name || ')');
  END IF;
  PERFORM public.jos_audit(p.factory_id, 'accounting', 'jos_correct_payment_method', 'jos_payments', _id, p.ref,
    jsonb_build_object('method', _method, 'account', _account, 'reason', v_reason),
    jsonb_build_object('method', p.method, 'account', p.account, 'amount', p.amount));
END;
$$;
REVOKE ALL ON FUNCTION public.jos_correct_payment_method(uuid, text, text, text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.jos_correct_payment_method(uuid, text, text, text) TO authenticated;

NOTIFY pgrst, 'reload schema';
