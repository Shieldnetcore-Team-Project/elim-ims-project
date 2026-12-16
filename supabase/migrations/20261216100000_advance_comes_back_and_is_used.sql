-- ============================================================================
-- Advance payments: goods returned give the advance back, and an advance is
-- always taken off what is owed (16 Dec 2026)
-- ----------------------------------------------------------------------------
-- User (2026-12-16), with IKP Store (Lugbe): paid in advance, goods from the
-- advance were returned, and the next supply still shows 30,000 owing: "it
-- should be deducting from the advance payment and this should be implemented
-- on all distributors and other advance payment transactions".
--
-- What went wrong: the returned supply (795,000) had been paid from the
-- advance. The return made it credit again, then the Lugbe rule of 5 Dec ("a
-- return leaves no advance") cleared it, as if it were goods and not the
-- customer's own money. The invoice also went on reading "from advance".
--
--   1. sales.credit_applied comes down with the invoice when goods come off
--      it (every return / supply edit, both factories).
--   2. Lugbe distributor returns: what had been paid FROM THE ADVANCE goes
--      back to the advance (after anything else they owe). The rest of the
--      5 Dec rule stands: no new advance from returned goods.
--   3. Any distributor / customer with no marketer who has an advance and
--      owes on an invoice or a balance b/f: the advance is taken off it,
--      oldest first, by itself, at the end of whatever transaction left them
--      with both. (New supplies already took it: _post_sale.) The Retail
--      Shop's own credit sales and marketers' customers: unchanged.
--   4. Puts right what is already there, and lists each account changed.
-- Safe to run again. Paste into the Supabase SQL Editor ("run without RLS").
-- ============================================================================

-- ============ 1. The advance used on an invoice never exceeds the invoice ============
CREATE OR REPLACE FUNCTION public._sale_release_advance()
RETURNS trigger LANGUAGE plpgsql SET search_path = public AS $$
DECLARE
  v_over numeric := COALESCE(NEW.amount_paid, 0) + COALESCE(NEW.credit_applied, 0) + COALESCE(NEW.balance, 0)
                    - NEW.grand_total;
BEGIN
  IF v_over > 0 THEN NEW.credit_applied := GREATEST(NEW.credit_applied - v_over, 0); END IF;
  RETURN NEW;
END;
$$;
DROP TRIGGER IF EXISTS trg_sale_release_advance ON public.sales;
CREATE TRIGGER trg_sale_release_advance BEFORE UPDATE OF grand_total ON public.sales
  FOR EACH ROW WHEN (NEW.grand_total < OLD.grand_total AND NEW.credit_applied > 0)
  EXECUTE FUNCTION public._sale_release_advance();

-- ============ 2. Lugbe distributor returns keep the customer's own advance ============
DROP FUNCTION IF EXISTS public._lugbe_distributor_return_no_advance(text, uuid);
DROP FUNCTION IF EXISTS public._settle_distributor_return_credit(uuid, numeric, text, uuid);

-- As 20261205120000; p_keep of it was paid from the advance and is not cleared.
CREATE OR REPLACE FUNCTION public._settle_distributor_return_credit(
  p_customer uuid, p_amount numeric, p_reference text, p_uid uuid, p_keep numeric DEFAULT 0)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE
  v_cust customers%ROWTYPE;
  v_amt numeric;
  v_applied numeric := 0;
  v_kept numeric;
  v_cleared numeric;
  v_take numeric;
  v_d record;
  v_first_debt uuid;
BEGIN
  SELECT * INTO v_cust FROM customers WHERE id = p_customer FOR UPDATE;
  IF NOT FOUND THEN RETURN jsonb_build_object('applied', 0, 'cleared', 0, 'kept', 0); END IF;
  v_amt := LEAST(COALESCE(p_amount, 0), GREATEST(COALESCE(v_cust.credit_balance, 0), 0));
  IF v_amt <= 0 THEN RETURN jsonb_build_object('applied', 0, 'cleared', 0, 'kept', 0); END IF;

  FOR v_d IN
    SELECT * FROM debts
     WHERE customer_id = p_customer AND outstanding > 0
     ORDER BY created_at, id FOR UPDATE
  LOOP
    EXIT WHEN v_applied >= v_amt;
    v_take := LEAST(v_d.outstanding, v_amt - v_applied);
    UPDATE debts
       SET outstanding = outstanding - v_take,
           amount_paid = amount_paid + v_take,
           status = CASE WHEN outstanding - v_take = 0 THEN 'paid'::debt_status ELSE 'partial'::debt_status END,
           updated_at = now()
     WHERE id = v_d.id;
    IF v_d.sale_id IS NOT NULL THEN
      UPDATE sales
         SET balance = GREATEST(balance - v_take, 0),
             credit_applied = COALESCE(credit_applied, 0) + v_take
       WHERE id = v_d.sale_id;
    END IF;
    v_first_debt := COALESCE(v_first_debt, v_d.id);
    v_applied := v_applied + v_take;
  END LOOP;

  v_kept := LEAST(GREATEST(COALESCE(p_keep, 0), 0), v_amt - v_applied);
  v_cleared := v_amt - v_applied - v_kept;

  UPDATE customers
     SET credit_balance = GREATEST(credit_balance - v_applied - v_cleared, 0),
         outstanding_balance = GREATEST(outstanding_balance - v_applied, 0),
         updated_at = now()
   WHERE id = p_customer;

  IF v_applied + v_cleared > 0 THEN
    PERFORM public._customer_ledger_post(
      v_cust.factory_id, p_customer, 'CREDIT_ADJUSTMENT', 'sales_return', gen_random_uuid(), NULL, NULL,
      v_first_debt, 0, 0, v_applied, -(v_applied + v_cleared), -v_applied, NULL,
      'Returned products cleared off the account (' || COALESCE(p_reference, 'return') || ')',
      CASE WHEN v_cleared > 0
           THEN 'No advance kept: ' || v_cleared::text || ' cleared (nothing else owed)' END,
      NULL, NULL, p_uid);
  END IF;

  RETURN jsonb_build_object('applied', v_applied, 'cleared', v_cleared, 'kept', v_kept);
END;
$$;
REVOKE ALL ON FUNCTION public._settle_distributor_return_credit(uuid, numeric, text, uuid, numeric) FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION public._lugbe_distributor_return_no_advance(
  p_number text, p_uid uuid, p_from_advance numeric DEFAULT 0)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE
  v_like text := replace(replace(replace(p_number, '\', '\\'), '%', '\%'), '_', '\_') || '-%';
  v_customer uuid;
  v_cr numeric;
  v_s jsonb;
  v_applied numeric;
  v_kept numeric;
BEGIN
  SELECT r.customer_id, SUM(r.credit_added) INTO v_customer, v_cr
    FROM sales_returns r
    JOIN customers c ON c.id = r.customer_id
    JOIN factories f ON f.id = r.factory_id
   WHERE (r.return_number = p_number OR r.return_number LIKE v_like)
     AND r.sales_rep_id IS NULL AND r.status <> 'cancelled' AND r.credit_added > 0
     AND f.code = 'lugbe' AND c.sales_rep_id IS NULL
   GROUP BY r.customer_id;
  IF v_customer IS NULL OR COALESCE(v_cr, 0) <= 0 THEN
    RETURN jsonb_build_object('applied', 0, 'cleared', 0, 'kept', 0, 'credit', 0);
  END IF;
  v_s := public._settle_distributor_return_credit(v_customer, v_cr, p_number, p_uid, p_from_advance);
  v_applied := (v_s->>'applied')::numeric;
  v_kept := (v_s->>'kept')::numeric;
  UPDATE sales_returns
     SET debt_reduced = debt_reduced + round(credit_added * v_applied / v_cr, 2),
         credit_added = round(credit_added * v_kept / v_cr, 2)
   WHERE (return_number = p_number OR return_number LIKE v_like)
     AND sales_rep_id IS NULL AND status <> 'cancelled' AND credit_added > 0;
  RETURN v_s || jsonb_build_object('credit', v_cr, 'customer_id', v_customer);
END;
$$;
REVOKE ALL ON FUNCTION public._lugbe_distributor_return_no_advance(text, uuid, numeric) FROM PUBLIC, anon, authenticated;

-- As 20261205120000, telling the Lugbe step how much had come from the advance.
CREATE OR REPLACE FUNCTION public.warehouse_receive_customer_return(payload jsonb)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE
  v_date date := COALESCE(NULLIF(payload->>'return_date', '')::date, public._lagos_today());
  v_customer uuid := NULLIF(payload->>'customer_id', '')::uuid;
  v_used numeric;
  v jsonb;
  v_s jsonb;
BEGIN
  IF NOT (public.has_permission(auth.uid(), 'sales-returns'::module_key, 'submit'::action_key)
       OR public.has_permission(auth.uid(), 'distribution'::module_key, 'submit'::action_key)) THEN
    RAISE EXCEPTION 'Insufficient permissions';
  END IF;
  PERFORM public._check_return_day(v_date, NULL);
  PERFORM 1 FROM customers WHERE id = v_customer FOR UPDATE;
  v_used := (SELECT COALESCE(SUM(credit_applied), 0) FROM sales WHERE customer_id = v_customer);
  v := public._warehouse_customer_return_core(payload || jsonb_build_object('return_date', v_date));
  -- The advance released from their invoices by this return.
  v_used := v_used - (SELECT COALESCE(SUM(credit_applied), 0) FROM sales WHERE customer_id = v_customer);
  v_s := public._lugbe_distributor_return_no_advance(v->>'return_number', auth.uid(), v_used);
  IF (v_s->>'credit')::numeric > 0 THEN
    v := v || jsonb_build_object(
      'debt_reduced', COALESCE((v->>'debt_reduced')::numeric, 0) + (v_s->>'applied')::numeric,
      'credit_added', GREATEST(COALESCE((v->>'credit_added')::numeric, 0)
                               - (v_s->>'applied')::numeric - (v_s->>'cleared')::numeric, 0),
      'cleared', (v_s->>'cleared')::numeric);
  END IF;
  IF v_date < public._lagos_today() THEN PERFORM public._redate_customer_return(v->>'return_number', v_date); END IF;
  RETURN v;
END;
$$;
REVOKE ALL ON FUNCTION public.warehouse_receive_customer_return(jsonb) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.warehouse_receive_customer_return(jsonb) TO authenticated;

-- ============ 3. An advance is taken off whatever is owed ============
CREATE OR REPLACE FUNCTION public._apply_customer_advance(p_customer uuid, p_uid uuid)
RETURNS numeric LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE
  v_cust customers%ROWTYPE;
  v_left numeric;
  v_take numeric;
  v_total numeric := 0;
  v_invoice text;
  v_d record;
BEGIN
  SELECT * INTO v_cust FROM customers WHERE id = p_customer FOR UPDATE;
  IF NOT FOUND OR v_cust.sales_rep_id IS NOT NULL THEN RETURN 0; END IF;
  v_left := COALESCE(v_cust.credit_balance, 0);

  FOR v_d IN
    SELECT * FROM debts
     WHERE customer_id = p_customer AND outstanding > 0 AND sales_rep_id IS NULL
     ORDER BY created_at, id FOR UPDATE
  LOOP
    EXIT WHEN v_left <= 0;
    v_take := LEAST(v_d.outstanding, v_left);
    UPDATE debts
       SET outstanding = outstanding - v_take,
           amount_paid = amount_paid + v_take,
           status = CASE WHEN outstanding - v_take = 0 THEN 'paid'::debt_status ELSE 'partial'::debt_status END,
           updated_at = now()
     WHERE id = v_d.id;
    v_invoice := NULL;
    IF v_d.sale_id IS NOT NULL THEN
      UPDATE sales
         SET balance = GREATEST(balance - v_take, 0),
             credit_applied = COALESCE(credit_applied, 0) + v_take
       WHERE id = v_d.sale_id
       RETURNING invoice_number INTO v_invoice;
    END IF;
    UPDATE customers
       SET credit_balance = credit_balance - v_take,
           outstanding_balance = GREATEST(outstanding_balance - v_take, 0),
           updated_at = now()
     WHERE id = p_customer;
    PERFORM public._customer_ledger_post(
      v_cust.factory_id, p_customer, 'ADVANCE_APPLIED', 'advance_used', gen_random_uuid(), v_d.sale_id, NULL, v_d.id,
      0, 0, v_take, -v_take, -v_take, NULL,
      'Advance applied to ' || COALESCE(v_invoice, 'balance brought forward'), NULL, NULL, NULL, p_uid);
    v_left := v_left - v_take;
    v_total := v_total + v_take;
  END LOOP;
  RETURN v_total;
END;
$$;
REVOKE ALL ON FUNCTION public._apply_customer_advance(uuid, uuid) FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION public._customer_advance_auto()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
BEGIN
  PERFORM public._apply_customer_advance(NEW.id, auth.uid());
  RETURN NULL;
END;
$$;
REVOKE ALL ON FUNCTION public._customer_advance_auto() FROM PUBLIC, anon, authenticated;
-- Deferred: a correction reverses and posts again in one transaction, so only
-- what it ends with counts.
DROP TRIGGER IF EXISTS trg_customer_advance_auto ON public.customers;
CREATE CONSTRAINT TRIGGER trg_customer_advance_auto
  AFTER UPDATE OF credit_balance, outstanding_balance ON public.customers
  DEFERRABLE INITIALLY DEFERRED
  FOR EACH ROW WHEN (NEW.credit_balance > 0 AND NEW.outstanding_balance > 0 AND NEW.sales_rep_id IS NULL)
  EXECUTE FUNCTION public._customer_advance_auto();

-- ============ 4. What is already there ============
CREATE TEMP TABLE IF NOT EXISTS _advance_fix(
  customer_id uuid PRIMARY KEY, factory text, customer text, given_back numeric DEFAULT 0,
  taken_off_owed numeric DEFAULT 0, advance_now numeric, owes_now numeric) ON COMMIT PRESERVE ROWS;
TRUNCATE _advance_fix;

CREATE OR REPLACE FUNCTION public._repair_returned_advances()
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, pg_temp AS $$
DECLARE
  v_over jsonb;      -- sale id -> advance still standing on goods that came back
  v_r record;
  v_s record;
  v_left numeric;
  v_take numeric;
  v_back numeric;
BEGIN
  v_over := COALESCE((
    SELECT jsonb_object_agg(s.id, LEAST(s.credit_applied, s.amount_paid + s.credit_applied + s.balance - s.grand_total))
      FROM sales s
     WHERE s.status = 'posted' AND s.deleted_at IS NULL AND s.credit_applied > 0
       AND s.amount_paid + s.credit_applied + s.balance > s.grand_total
       AND EXISTS (SELECT 1 FROM sales_returns r WHERE r.sale_id = s.id AND r.status <> 'cancelled')), '{}'::jsonb);

  -- Lugbe: what each return cleared, up to the advance its invoices had used.
  FOR v_r IN
    SELECT t.customer_id, c.name, c.factory_id, f.code AS factory,
           substring(t.description FROM '\((SR-[^)]*)\)') AS num,
           substring(t.notes FROM 'No advance kept: ([0-9.]+) cleared')::numeric AS cleared
      FROM customer_account_transactions t
      JOIN customers c ON c.id = t.customer_id
      JOIN factories f ON f.id = c.factory_id
     WHERE t.txn_type = 'CREDIT_ADJUSTMENT' AND t.reference_type = 'sales_return'
       AND t.notes LIKE 'No advance kept: %' AND c.sales_rep_id IS NULL
     ORDER BY t.seq
  LOOP
    CONTINUE WHEN v_r.num IS NULL;
    v_left := COALESCE(v_r.cleared, 0);
    v_back := 0;
    FOR v_s IN
      SELECT DISTINCT r.sale_id FROM sales_returns r
       WHERE r.customer_id = v_r.customer_id AND r.sale_id IS NOT NULL AND r.status <> 'cancelled'
         AND (r.return_number = v_r.num OR starts_with(r.return_number, v_r.num || '-'))
    LOOP
      v_take := LEAST(v_left, COALESCE((v_over->>v_s.sale_id::text)::numeric, 0));
      CONTINUE WHEN v_take <= 0;
      UPDATE sales SET credit_applied = credit_applied - v_take WHERE id = v_s.sale_id;
      v_over := jsonb_set(v_over, ARRAY[v_s.sale_id::text],
                          to_jsonb((v_over->>v_s.sale_id::text)::numeric - v_take));
      v_left := v_left - v_take;
      v_back := v_back + v_take;
    END LOOP;
    CONTINUE WHEN v_back <= 0;
    UPDATE customers SET credit_balance = credit_balance + v_back, updated_at = now() WHERE id = v_r.customer_id;
    PERFORM public._customer_ledger_post(
      v_r.factory_id, v_r.customer_id, 'ADVANCE_RESTORED', 'sales_return', gen_random_uuid(), NULL, NULL, NULL,
      0, 0, 0, v_back, 0, NULL, 'Advance given back for returned products (' || v_r.num || ')',
      'Paid from their advance; cleared by mistake when the goods were returned', NULL, NULL, auth.uid());
    INSERT INTO audit_logs(user_id, factory_id, action, entity, entity_id, new_value)
    VALUES (auth.uid(), v_r.factory_id, 'return_advance_given_back', 'customers', v_r.customer_id::text,
            jsonb_build_object('customer', v_r.name, 'return_number', v_r.num, 'given_back', v_back));
    INSERT INTO _advance_fix(customer_id, factory, customer, given_back)
    VALUES (v_r.customer_id, v_r.factory, v_r.name, v_back)
    ON CONFLICT (customer_id) DO UPDATE SET given_back = _advance_fix.given_back + EXCLUDED.given_back;
  END LOOP;

  -- The others (credit already given back at the return): the invoice only.
  UPDATE sales s SET credit_applied = s.credit_applied - (v_over->>s.id::text)::numeric
   WHERE v_over ? s.id::text AND (v_over->>s.id::text)::numeric > 0;

  -- Both factories: an advance beside something owed.
  FOR v_r IN
    SELECT c.id, c.name, f.code AS factory FROM customers c JOIN factories f ON f.id = c.factory_id
     WHERE c.credit_balance > 0 AND c.sales_rep_id IS NULL
       AND EXISTS (SELECT 1 FROM debts d WHERE d.customer_id = c.id AND d.outstanding > 0 AND d.sales_rep_id IS NULL)
  LOOP
    v_take := public._apply_customer_advance(v_r.id, auth.uid());
    CONTINUE WHEN v_take <= 0;
    INSERT INTO _advance_fix(customer_id, factory, customer, taken_off_owed)
    VALUES (v_r.id, v_r.factory, v_r.name, v_take)
    ON CONFLICT (customer_id) DO UPDATE SET taken_off_owed = EXCLUDED.taken_off_owed;
  END LOOP;

  UPDATE _advance_fix x SET advance_now = c.credit_balance, owes_now = c.outstanding_balance
    FROM customers c WHERE c.id = x.customer_id;
END;
$$;
REVOKE ALL ON FUNCTION public._repair_returned_advances() FROM PUBLIC, anon, authenticated;

SELECT public._repair_returned_advances();

NOTIFY pgrst, 'reload schema';

SELECT factory, customer, given_back, taken_off_owed, advance_now, owes_now FROM _advance_fix
UNION ALL
SELECT NULL, 'Nothing to put right', NULL, NULL, NULL, NULL WHERE NOT EXISTS (SELECT 1 FROM _advance_fix)
ORDER BY 1, 2;
