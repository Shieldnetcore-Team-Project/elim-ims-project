-- ============================================================================
-- Customer statement: balances brought forward stand at the top (11 Dec 2026)
-- ----------------------------------------------------------------------------
-- User (2026-12-11): "please add all the bbf to the top of the page so that
-- all record can be seen and be accurate" -- e.g. Ebeano 1,747,550 and Next
-- Cash & Carry 6,082,000 from the sheet "OUTSTANDING AS AT 28/10/26" were
-- loaded on 4 Dec and stood in the middle of December on the statement.
--
-- _customer_ledger_by_date: an OPENING_BALANCE entry is dated the day it was
-- owed (its debt's date -- 28 Oct for that sheet), never later than the
-- account's first other entry, and stands before anything else that day.
-- Balances are worked out again in that order; the last one is unchanged.
-- Its seq is now the statement order (1, 2, 3 ...), and customer_statement
-- lists the lines in that order.
-- Same rule as the app's statement (src/lib/ledger-dates.ts).
-- Display only: no ledger entry, balance or payment is changed. Idempotent.
-- Paste into the Supabase SQL Editor.
-- ============================================================================

CREATE OR REPLACE FUNCTION public._customer_ledger_by_date(p_customer uuid)
RETURNS TABLE(id uuid, seq bigint, day date, credit_after numeric, debt_after numeric)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public AS $$
  WITH e0 AS (
    SELECT t.id, t.seq, t.credit_delta, t.debt_delta, t.credit_after, t.debt_after,
           (t.txn_type = 'OPENING_BALANCE') AS bf,
           COALESCE(
             CASE WHEN t.txn_type IN ('DEBT_SETTLEMENT', 'CUSTOMER_PAYMENT', 'ADVANCE_PAYMENT') THEN p.payment_date END,
             CASE WHEN t.reference_type = 'sale' AND t.txn_type IN ('SALE', 'ADVANCE_APPLIED', 'ADVANCE_PAYMENT') THEN s.sale_date END,
             CASE WHEN t.txn_type = 'OPENING_BALANCE' THEN (d.created_at AT TIME ZONE 'Africa/Lagos')::date END,
             (t.created_at AT TIME ZONE 'Africa/Lagos')::date)::date AS day
      FROM customer_account_transactions t
      LEFT JOIN payments_received p ON p.id = t.payment_id
      LEFT JOIN sales s ON s.id = t.sale_id
      LEFT JOIN debts d ON d.id = t.debt_id AND d.sale_id IS NULL
     WHERE t.customer_id = p_customer
  ), f AS (
    SELECT min(e0.day) AS first FROM e0 WHERE NOT e0.bf
  ), e AS (
    SELECT e0.id, e0.seq, e0.credit_delta, e0.debt_delta, e0.credit_after, e0.debt_after, e0.bf,
           CASE WHEN e0.bf AND f.first IS NOT NULL AND f.first < e0.day THEN f.first ELSE e0.day END AS day
      FROM e0 CROSS JOIN f
  ), b AS (
    SELECT (array_agg(e.credit_after ORDER BY e.seq DESC))[1] - SUM(e.credit_delta) AS credit0,
           (array_agg(e.debt_after ORDER BY e.seq DESC))[1] - SUM(e.debt_delta) AS debt0
      FROM e
  ), r AS (
    SELECT e.id, e.seq, e.day, e.bf,
           b.credit0 + SUM(e.credit_delta) OVER w AS c, b.debt0 + SUM(e.debt_delta) OVER w AS d
      FROM e CROSS JOIN b
    WINDOW w AS (ORDER BY e.day, e.bf DESC, e.seq ROWS UNBOUNDED PRECEDING)
  )
  SELECT r.id, row_number() OVER (ORDER BY r.day, r.bf DESC, r.seq), r.day, GREATEST(r.c, 0) + GREATEST(-r.d, 0), GREATEST(r.d, 0) + GREATEST(-r.c, 0) FROM r;
$$;
REVOKE ALL ON FUNCTION public._customer_ledger_by_date(uuid) FROM PUBLIC, anon, authenticated;

-- customer_statement: as 20261207130000, lines in the statement order.
CREATE OR REPLACE FUNCTION public.customer_statement(p_customer uuid, p_from date DEFAULT NULL, p_to date DEFAULT NULL)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public AS $$
DECLARE
  v_cust customers%ROWTYPE;
  v_rep sales_reps%ROWTYPE;
  v_open record;
  v_close record;
  v_lines jsonb;
  v_invoices jsonb;
  v_payments jsonb;
  v_returns jsonb;
  v_history jsonb;
BEGIN
  IF NOT public._customer_can_view(p_customer) THEN RAISE EXCEPTION 'Insufficient permissions'; END IF;
  SELECT * INTO v_cust FROM customers WHERE id = p_customer;
  IF NOT FOUND THEN RAISE EXCEPTION 'Customer not found'; END IF;
  SELECT * INTO v_rep FROM sales_reps WHERE id = v_cust.sales_rep_id;
  IF p_from IS NOT NULL AND p_to IS NOT NULL AND p_from > p_to THEN RAISE EXCEPTION 'The start date is after the end date'; END IF;

  SELECT credit_after, debt_after INTO v_open FROM public._customer_ledger_by_date(p_customer)
   WHERE p_from IS NOT NULL AND day < p_from
   ORDER BY day DESC, seq DESC LIMIT 1;
  SELECT credit_after, debt_after INTO v_close FROM public._customer_ledger_by_date(p_customer)
   WHERE p_to IS NULL OR day <= p_to
   ORDER BY day DESC, seq DESC LIMIT 1;

  SELECT COALESCE(jsonb_agg(jsonb_build_object(
           'seq', t.seq, 'date', l.day, 'type', t.txn_type,
           'reference', COALESCE(s.invoice_number, p.receipt_number, t.reference_type),
           'invoice', s.invoice_number, 'invoice_date', s.sale_date,
           'receipt', p.receipt_number, 'payment_date', p.payment_date,
           'description', t.description, 'notes', t.notes,
           'goods', t.goods_value, 'paid', t.cash_paid, 'advance_used', t.advance_used,
           'debt_delta', t.debt_delta, 'credit_delta', t.credit_delta,
           'debt_after', l.debt_after, 'credit_after', l.credit_after,
           'method', COALESCE(p.payment_method::text, t.payment_method::text),
           'items', CASE WHEN t.txn_type = 'SALE' THEN COALESCE((SELECT jsonb_agg(jsonb_build_object(
                        'product', pr.name, 'unit', pr.unit, 'quantity', si.quantity, 'unit_price', si.unit_price,
                        'line_total', si.line_total) ORDER BY pr.name)
                      FROM sale_items si JOIN products pr ON pr.id = si.product_id WHERE si.sale_id = t.sale_id), '[]'::jsonb) END
         ) ORDER BY l.seq), '[]'::jsonb)
    INTO v_lines
    FROM public._customer_ledger_by_date(p_customer) l
    JOIN customer_account_transactions t ON t.id = l.id
    LEFT JOIN sales s ON s.id = t.sale_id
    LEFT JOIN payments_received p ON p.id = t.payment_id
   WHERE (p_from IS NULL OR l.day >= p_from)
     AND (p_to IS NULL OR l.day <= p_to);

  -- Invoices dated in the period, plus any older invoice still owing.
  SELECT COALESCE(jsonb_agg(x ORDER BY (x->>'sale_date'), (x->>'invoice_number')), '[]'::jsonb) INTO v_invoices FROM (
    SELECT jsonb_build_object(
      'sale_id', s.id, 'invoice_number', s.invoice_number, 'sale_date', s.sale_date, 'status', s.status,
      'in_period', (p_from IS NULL OR s.sale_date >= p_from) AND (p_to IS NULL OR s.sale_date <= p_to),
      'marketer', ar.full_name, 'van_sale', s.sales_rep_id IS NOT NULL,
      'grand_total', s.grand_total, 'advance_applied', s.credit_applied,
      'written_off', CASE WHEN d.writeoff_status = 'posted' THEN COALESCE(d.writeoff_amount, 0) ELSE 0 END,
      'outstanding', COALESCE(d.outstanding, 0), 'due_date', d.due_date, 'paid_at', d.paid_at,
      'paid', s.grand_total - COALESCE(d.outstanding, 0) - CASE WHEN d.writeoff_status = 'posted' THEN COALESCE(d.writeoff_amount, 0) ELSE 0 END,
      'items', COALESCE((SELECT jsonb_agg(jsonb_build_object('product', pr.name, 'unit', pr.unit, 'quantity', si.quantity,
                   'unit_price', si.unit_price, 'line_total', si.line_total) ORDER BY pr.name)
                 FROM sale_items si JOIN products pr ON pr.id = si.product_id WHERE si.sale_id = s.id), '[]'::jsonb),
      'payments', COALESCE((
          SELECT jsonb_agg(y ORDER BY y->>'date', y->>'receipt') FROM (
            SELECT jsonb_build_object('receipt', p.receipt_number, 'date', p.payment_date, 'method', p.payment_method,
                                      'amount', p.amount, 'kind', 'at sale') AS y
              FROM payments_received p WHERE p.sale_id = s.id AND p.at_point_of_sale AND p.status NOT IN ('reversed','rejected')
            UNION ALL
            SELECT jsonb_build_object('receipt', p.receipt_number, 'date', COALESCE(p.payment_date, (t.created_at AT TIME ZONE 'Africa/Lagos')::date),
                                      'method', COALESCE(p.payment_method, t.payment_method), 'amount', t.cash_paid, 'kind', 'allocated')
              FROM customer_account_transactions t LEFT JOIN payments_received p ON p.id = t.payment_id
             WHERE t.sale_id = s.id AND t.txn_type = 'DEBT_SETTLEMENT'
            UNION ALL
            SELECT jsonb_build_object('receipt', NULL, 'date', (t.created_at AT TIME ZONE 'Africa/Lagos')::date,
                                      'method', NULL, 'amount', t.advance_used, 'kind', 'advance')
              FROM customer_account_transactions t
             WHERE t.sale_id = s.id AND t.txn_type = 'ADVANCE_APPLIED'
          ) z), '[]'::jsonb)
    ) AS x
    FROM sales s
    LEFT JOIN debts d ON d.sale_id = s.id
    LEFT JOIN sales_reps ar ON ar.id = s.account_rep_id
   WHERE s.customer_id = p_customer AND s.status = 'posted' AND s.deleted_at IS NULL AND NOT COALESCE(s.is_pr, false)
     AND (p_to IS NULL OR s.sale_date <= p_to)
     AND ((p_from IS NULL OR s.sale_date >= p_from) OR COALESCE(d.outstanding, 0) > 0)
  ) q;

  SELECT COALESCE(jsonb_agg(jsonb_build_object(
           'payment_id', p.id, 'receipt', p.receipt_number, 'date', p.payment_date, 'amount', p.amount,
           'method', p.payment_method, 'status', p.status, 'review_status', p.review_status, 'remarks', p.remarks,
           'at_point_of_sale', p.at_point_of_sale, 'collected_by', cr.full_name,
           'allocations', CASE WHEN p.at_point_of_sale THEN jsonb_build_array(jsonb_build_object('invoice', ps.invoice_number, 'amount', p.amount))
             ELSE COALESCE((SELECT jsonb_agg(jsonb_build_object('invoice', COALESCE(ss.invoice_number, 'Opening / adjusted debt'), 'amount', t.cash_paid) ORDER BY t.seq)
                     FROM customer_account_transactions t LEFT JOIN sales ss ON ss.id = t.sale_id
                    WHERE t.payment_id = p.id AND t.txn_type = 'DEBT_SETTLEMENT'), '[]'::jsonb)
                || COALESCE((SELECT jsonb_agg(jsonb_build_object('invoice', 'Held as advance', 'amount', t.credit_delta))
                     FROM customer_account_transactions t
                    WHERE t.payment_id = p.id AND t.txn_type IN ('CUSTOMER_PAYMENT','ADVANCE_PAYMENT')), '[]'::jsonb) END
         ) ORDER BY p.payment_date DESC, p.receipt_number DESC), '[]'::jsonb)
    INTO v_payments
    FROM payments_received p
    LEFT JOIN sales ps ON ps.id = p.sale_id
    LEFT JOIN sales_reps cr ON cr.id = p.collected_by_rep
   WHERE p.customer_id = p_customer
     AND (p_from IS NULL OR p.payment_date >= p_from) AND (p_to IS NULL OR p.payment_date <= p_to);

  SELECT COALESCE(jsonb_agg(jsonb_build_object(
           'return_number', r.return_number, 'date', (r.received_at AT TIME ZONE 'Africa/Lagos')::date,
           'product', pr.name, 'unit', COALESCE(r.unit, pr.unit), 'quantity', r.quantity_returned,
           'accepted', r.accepted_quantity, 'status', r.status, 'reason', r.reason, 'invoice', s.invoice_number)
           ORDER BY r.received_at), '[]'::jsonb)
    INTO v_returns
    FROM sales_returns r
    JOIN products pr ON pr.id = r.product_id
    LEFT JOIN sales s ON s.id = r.sale_id
   WHERE r.customer_id = p_customer
     AND (p_from IS NULL OR (r.received_at AT TIME ZONE 'Africa/Lagos')::date >= p_from)
     AND (p_to IS NULL OR (r.received_at AT TIME ZONE 'Africa/Lagos')::date <= p_to);

  SELECT COALESCE(jsonb_agg(jsonb_build_object('from', fr.full_name, 'to', tr.full_name, 'reason', h.reason,
                                               'changed_at', h.changed_at) ORDER BY h.changed_at), '[]'::jsonb)
    INTO v_history
    FROM customer_marketer_history h
    LEFT JOIN sales_reps fr ON fr.id = h.from_rep_id
    LEFT JOIN sales_reps tr ON tr.id = h.to_rep_id
   WHERE h.customer_id = p_customer;

  RETURN jsonb_build_object(
    'customer', jsonb_build_object('id', v_cust.id, 'name', v_cust.name, 'phone', v_cust.phone, 'address', v_cust.address,
                                   'email', v_cust.email, 'status', v_cust.status, 'notes', v_cust.notes,
                                   'registered', v_cust.registered, 'registered_at', v_cust.created_at,
                                   'credit_limit', v_cust.credit_limit, 'credit_days', v_cust.credit_days,
                                   'outstanding_balance', v_cust.outstanding_balance, 'advance', v_cust.credit_balance),
    'marketer', CASE WHEN v_rep.id IS NULL THEN NULL ELSE jsonb_build_object('id', v_rep.id, 'name', v_rep.full_name, 'code', v_rep.code) END,
    'from', p_from, 'to', p_to,
    'opening', jsonb_build_object('debt', COALESCE(v_open.debt_after, 0), 'advance', COALESCE(v_open.credit_after, 0)),
    'closing', jsonb_build_object('debt', COALESCE(v_close.debt_after, 0), 'advance', COALESCE(v_close.credit_after, 0)),
    'lines', v_lines, 'invoices', v_invoices, 'payments', v_payments, 'returns', v_returns,
    'marketer_history', v_history,
    'first_purchase', (SELECT MIN(sale_date) FROM sales WHERE customer_id = p_customer AND status = 'posted' AND deleted_at IS NULL),
    'generated_at', now());
END;
$$;
REVOKE ALL ON FUNCTION public.customer_statement(uuid, date, date) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.customer_statement(uuid, date, date) TO authenticated;

NOTIFY pgrst, 'reload schema';
