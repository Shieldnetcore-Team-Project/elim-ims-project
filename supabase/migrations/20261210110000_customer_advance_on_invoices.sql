-- ============================================================================
-- Advance payments: shown with the customer and on every invoice (10 Dec 2026)
-- ----------------------------------------------------------------------------
-- User (2026-12-10), both factories, all distributors and customers: "If they
-- pay advance it should be reading on our system under their name that they
-- have money with us and when printing invoice it should show the balance
-- they have with us in the invoice."
--
-- An advance already works: record_payment keeps whatever is more than the
-- customer owes as customers.credit_balance, and _post_sale takes each new
-- supply out of it first (sales.credit_applied). It was not shown anywhere,
-- and an invoice paid from the advance read "Amount paid 0" -- so it looked
-- unpaid and a second payment was entered.
--
--   * sale_invoice_party: the customer now carries credit_balance (the
--     advance held) and outstanding_balance, for the printed invoice.
--   * customer_money(customer): advance held and amount owed, for the
--     Accountant's customer window and payment form. Same rights as
--     sale_invoice_party (sales or finance view), own factory only.
-- Read only. Otherwise sale_invoice_party is as 20261109150000.
-- Paste into the Supabase SQL Editor (choose "run without RLS" if asked).
-- ============================================================================

CREATE OR REPLACE FUNCTION public.sale_invoice_party(p_sale uuid)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public AS $fn$
DECLARE
  v_sale sales%ROWTYPE;
BEGIN
  IF NOT (public.has_permission(auth.uid(), 'sales'::module_key, 'view'::action_key)
       OR public.has_permission(auth.uid(), 'finance'::module_key, 'view'::action_key)
       OR public._marketer_can_view(COALESCE(
            (SELECT account_rep_id FROM sales WHERE id = p_sale),
            (SELECT sales_rep_id FROM sales WHERE id = p_sale)), true)) THEN
    RAISE EXCEPTION 'Insufficient permissions';
  END IF;
  SELECT * INTO v_sale FROM sales WHERE id = p_sale;
  IF NOT FOUND THEN RAISE EXCEPTION 'Sale not found'; END IF;

  RETURN jsonb_build_object(
    'seller', (SELECT jsonb_build_object('id', r.id, 'code', r.code, 'name', r.full_name, 'kind', r.kind)
                 FROM sales_reps r WHERE r.id = v_sale.sales_rep_id),
    'owner', (SELECT jsonb_build_object('id', r.id, 'code', r.code, 'name', r.full_name, 'kind', r.kind)
                FROM sales_reps r WHERE r.id = v_sale.account_rep_id),
    'customer', (SELECT jsonb_build_object(
                   'code', c.code,
                   'registered', c.registered,
                   'phone', c.phone,
                   'address', c.address,
                   'credit_balance', COALESCE(c.credit_balance, 0),
                   'outstanding_balance', COALESCE(c.outstanding_balance, 0)
                 )
                   FROM customers c WHERE c.id = v_sale.customer_id),
    'delivered', EXISTS (SELECT 1 FROM deliveries d WHERE d.sale_id = p_sale AND d.status <> 'cancelled'));
END;
$fn$;

CREATE OR REPLACE FUNCTION public.customer_money(p_customer uuid)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public AS $fn$
DECLARE
  v_uid uuid := auth.uid();
  v_c customers%ROWTYPE;
BEGIN
  IF NOT (public.has_permission(v_uid, 'sales'::module_key, 'view'::action_key)
       OR public.has_permission(v_uid, 'finance'::module_key, 'view'::action_key)) THEN
    RAISE EXCEPTION 'Insufficient permissions';
  END IF;
  SELECT * INTO v_c FROM customers WHERE id = p_customer;
  IF NOT FOUND THEN RETURN NULL; END IF;
  IF NOT public._works_in_factory(v_uid, v_c.factory_id) THEN
    RAISE EXCEPTION 'Insufficient permissions';
  END IF;
  RETURN jsonb_build_object(
    'advance', COALESCE(v_c.credit_balance, 0),
    'owed', COALESCE(v_c.outstanding_balance, 0));
END;
$fn$;
REVOKE ALL ON FUNCTION public.customer_money(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.customer_money(uuid) TO authenticated;

NOTIFY pgrst, 'reload schema';
