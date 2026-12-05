-- ============================================================================
-- Lugbe: products returned by a Distributor/Office Delivery customer leave
-- no advance on their account
-- ----------------------------------------------------------------------------
-- User (2026-12-05): "return any products returned from distributors/office
-- delivery to the warehouse, it should not be on their account like the
-- marketers, once the products are returned, it should permanently be
-- returned to the warehouse" -- "Advance/credit in Accounts, after returned,
-- the products should be cleared from the distributors account" -- "just in
-- lugbe not in kubwa".
--
-- The goods already went straight back into Warehouse stock. What was left
-- on the account was money: a return worth more than the invoice still owed
-- became an advance (customers.credit_balance) in Accounts. In Lugbe now:
--   * the return's value comes off the invoice it was bought on (as before);
--   * what is left comes off the distributor's other unpaid invoices and
--     brought-forward balances, oldest first;
--   * nothing is kept as an advance -- whatever is still left is cleared.
-- Only Warehouse sales / goods on no sale (sales_returns.sales_rep_id NULL)
-- of a customer with no marketer. Kubwa and marketers' customers: unchanged.
--
-- Also: the advances earlier Lugbe distributor returns created are cleared
-- the same way (the SELECT at the end lists each customer). Safe to run
-- again: a cleared return has credit_added 0 and is not taken twice.
-- ============================================================================

-- Takes p_amount of return credit off a customer: their unpaid debts first
-- (oldest first), the rest simply cleared. Never more than credit_balance.
CREATE OR REPLACE FUNCTION public._settle_distributor_return_credit(
  p_customer uuid, p_amount numeric, p_reference text, p_uid uuid)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE
  v_cust customers%ROWTYPE;
  v_amt numeric;
  v_applied numeric := 0;
  v_take numeric;
  v_d record;
  v_first_debt uuid;
BEGIN
  SELECT * INTO v_cust FROM customers WHERE id = p_customer FOR UPDATE;
  IF NOT FOUND THEN RETURN jsonb_build_object('applied', 0, 'cleared', 0); END IF;
  v_amt := LEAST(COALESCE(p_amount, 0), GREATEST(COALESCE(v_cust.credit_balance, 0), 0));
  IF v_amt <= 0 THEN RETURN jsonb_build_object('applied', 0, 'cleared', 0); END IF;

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

  UPDATE customers
     SET credit_balance = GREATEST(credit_balance - v_amt, 0),
         outstanding_balance = GREATEST(outstanding_balance - v_applied, 0),
         updated_at = now()
   WHERE id = p_customer;

  PERFORM public._customer_ledger_post(
    v_cust.factory_id, p_customer, 'CREDIT_ADJUSTMENT', 'sales_return', gen_random_uuid(), NULL, NULL,
    v_first_debt, 0, 0, v_applied, -v_amt, -v_applied, NULL,
    'Returned products cleared off the account (' || COALESCE(p_reference, 'return') || ')',
    CASE WHEN v_amt > v_applied
         THEN 'No advance kept: ' || (v_amt - v_applied)::text || ' cleared (nothing else owed)' END,
    NULL, NULL, p_uid);

  RETURN jsonb_build_object('applied', v_applied, 'cleared', v_amt - v_applied);
END;
$$;
REVOKE ALL ON FUNCTION public._settle_distributor_return_credit(uuid, numeric, text, uuid) FROM PUBLIC, anon, authenticated;

-- One return (its SR- number): settle the credit its Warehouse-sale lines
-- added, and mark those lines as debt cleared, no credit.
CREATE OR REPLACE FUNCTION public._lugbe_distributor_return_no_advance(p_number text, p_uid uuid)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE
  v_like text := replace(replace(replace(p_number, '\', '\\'), '%', '\%'), '_', '\_') || '-%';
  v_customer uuid;
  v_cr numeric;
  v_s jsonb;
  v_applied numeric;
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
    RETURN jsonb_build_object('applied', 0, 'cleared', 0, 'credit', 0);
  END IF;
  v_s := public._settle_distributor_return_credit(v_customer, v_cr, p_number, p_uid);
  v_applied := (v_s->>'applied')::numeric;
  UPDATE sales_returns
     SET debt_reduced = debt_reduced + round(credit_added * v_applied / v_cr, 2),
         credit_added = 0
   WHERE (return_number = p_number OR return_number LIKE v_like)
     AND sales_rep_id IS NULL AND status <> 'cancelled' AND credit_added > 0;
  RETURN v_s || jsonb_build_object('credit', v_cr, 'customer_id', v_customer);
END;
$$;
REVOKE ALL ON FUNCTION public._lugbe_distributor_return_no_advance(text, uuid) FROM PUBLIC, anon, authenticated;

-- The public return, as 20261103090000, plus the Lugbe step.
CREATE OR REPLACE FUNCTION public.warehouse_receive_customer_return(payload jsonb)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE
  v_date date := COALESCE(NULLIF(payload->>'return_date', '')::date, public._lagos_today());
  v jsonb;
  v_s jsonb;
BEGIN
  IF NOT (public.has_permission(auth.uid(), 'sales-returns'::module_key, 'submit'::action_key)
       OR public.has_permission(auth.uid(), 'distribution'::module_key, 'submit'::action_key)) THEN
    RAISE EXCEPTION 'Insufficient permissions';
  END IF;
  PERFORM public._check_return_day(v_date, NULL);
  v := public._warehouse_customer_return_core(payload || jsonb_build_object('return_date', v_date));
  -- Lugbe distributors / office delivery: no advance (2026-12-05).
  v_s := public._lugbe_distributor_return_no_advance(v->>'return_number', auth.uid());
  IF (v_s->>'credit')::numeric > 0 THEN
    v := v || jsonb_build_object(
      'debt_reduced', COALESCE((v->>'debt_reduced')::numeric, 0) + (v_s->>'applied')::numeric,
      'credit_added', GREATEST(COALESCE((v->>'credit_added')::numeric, 0) - (v_s->>'credit')::numeric, 0),
      'cleared', (v_s->>'cleared')::numeric);
  END IF;
  IF v_date < public._lagos_today() THEN PERFORM public._redate_customer_return(v->>'return_number', v_date); END IF;
  RETURN v;
END;
$$;
REVOKE ALL ON FUNCTION public.warehouse_receive_customer_return(jsonb) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.warehouse_receive_customer_return(jsonb) TO authenticated;

-- ============ Earlier Lugbe distributor returns ============
CREATE TEMP TABLE IF NOT EXISTS _lugbe_return_advance_fix(
  customer text, return_number text, credit_was numeric, off_owed numeric, cleared numeric,
  advance_now numeric, owes_now numeric) ON COMMIT PRESERVE ROWS;
TRUNCATE _lugbe_return_advance_fix;

DO $$
DECLARE r record; v_s jsonb;
BEGIN
  FOR r IN
    SELECT split_part(sr.return_number, '-', 1) || '-' || split_part(sr.return_number, '-', 2) || '-'
             || split_part(sr.return_number, '-', 3) AS num,
           c.id AS customer_id, c.name, MIN(sr.created_at) AS at
      FROM sales_returns sr
      JOIN customers c ON c.id = sr.customer_id
      JOIN factories f ON f.id = sr.factory_id
     WHERE f.code = 'lugbe' AND sr.sales_rep_id IS NULL AND c.sales_rep_id IS NULL
       AND sr.status <> 'cancelled' AND sr.credit_added > 0 AND sr.return_number LIKE 'SR-%'
     GROUP BY 1, c.id, c.name
     ORDER BY at
  LOOP
    v_s := public._lugbe_distributor_return_no_advance(r.num, auth.uid());
    CONTINUE WHEN COALESCE((v_s->>'credit')::numeric, 0) = 0;
    INSERT INTO audit_logs(user_id, factory_id, action, entity, entity_id, new_value)
    SELECT auth.uid(), c.factory_id, 'lugbe_distributor_return_no_advance', 'customers', c.id::text,
           jsonb_build_object('customer', c.name, 'return_number', r.num, 'result', v_s,
                              'reason', 'Distributor returns leave no advance in Lugbe (user, 2026-12-05)')
      FROM customers c WHERE c.id = r.customer_id;
    INSERT INTO _lugbe_return_advance_fix
    SELECT r.name, r.num, (v_s->>'credit')::numeric, (v_s->>'applied')::numeric, (v_s->>'cleared')::numeric,
           c.credit_balance, c.outstanding_balance
      FROM customers c WHERE c.id = r.customer_id;
  END LOOP;
END $$;

NOTIFY pgrst, 'reload schema';

SELECT * FROM _lugbe_return_advance_fix
UNION ALL
SELECT 'No earlier Lugbe distributor return left an advance', NULL, NULL, NULL, NULL, NULL, NULL
 WHERE NOT EXISTS (SELECT 1 FROM _lugbe_return_advance_fix)
ORDER BY 1, 2;
