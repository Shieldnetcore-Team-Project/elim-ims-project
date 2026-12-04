-- ============================================================================
-- Lugbe: Courage's and Sunday Obele's whole distributor history -> Marketer
-- ----------------------------------------------------------------------------
-- User (2026-12-04), on Courage Omohan's marketer page showing N0 everywhere:
-- "all transactions and activities of courage should be migrated from
-- distributors page to marketer and same with the other marketer Sunday".
-- 20261204150000 made them Lugbe marketers; their history stayed on the old
-- Distributor/Office Delivery customer record. Here, for each of them, that
-- record's history now belongs to the marketer (the way a marketer's
-- customer's history does -- the account_rep_id stamps every marketer page
-- reads):
--   * every invoice (sales) -> on the marketer's account, "sold direct"
--     (not from the marketer's van stock: the goods left the Warehouse with
--     the invoice, so no stock is added to or taken from the marketer);
--   * every debt, including balances brought forward -> the marketer's
--     customer debt; every payment -> collected on the marketer's account,
--     received by the factory (nothing "unremitted");
--   * jugs held -> held by the marketer (a 'merge' movement, as merging
--     marketers does);
--   * the record becomes the marketer's own account (customers.sales_rep_id,
--     logged in the marketer history) and leaves the Distributor/Office
--     Delivery lists for good (even while it still owes -- that debt now
--     shows on the marketer). Invoices, receipts and statements still print.
-- The marketer account cards (rep_sales_account): what was paid straight to
-- the factory on these accounts counts as handed in ("paid_to_factory",
-- inside cash_remitted), so balance owed by the marketer is not inflated by
-- money they never held. Nothing else changes for other marketers.
-- Lugbe only; names matched as in 20261204150000. Audit-logged. Safe to run
-- again (a moved account is skipped).
-- ============================================================================

CREATE TABLE IF NOT EXISTS public.marketer_former_accounts (
  customer_id uuid PRIMARY KEY REFERENCES public.customers(id) ON DELETE CASCADE,
  sales_rep_id uuid NOT NULL REFERENCES public.sales_reps(id) ON DELETE CASCADE,
  factory_id uuid NOT NULL REFERENCES public.factories(id) ON DELETE CASCADE,
  moved_at timestamptz NOT NULL DEFAULT now(),
  note text
);
ALTER TABLE public.marketer_former_accounts ENABLE ROW LEVEL SECURITY;
GRANT SELECT ON public.marketer_former_accounts TO authenticated;
GRANT ALL ON public.marketer_former_accounts TO service_role;
DROP POLICY IF EXISTS "marketer former accounts read" ON public.marketer_former_accounts;
CREATE POLICY "marketer former accounts read" ON public.marketer_former_accounts FOR SELECT TO authenticated
  USING (public.has_permission(auth.uid(), 'distribution'::module_key, 'view'::action_key)
      OR public.has_permission(auth.uid(), 'marketer-accounts'::module_key, 'view'::action_key)
      OR public.has_permission(auth.uid(), 'finance'::module_key, 'view'::action_key));

-- ---------------------------------------------------------------- the move
CREATE OR REPLACE FUNCTION public._move_distributor_to_marketer(p_customer uuid, p_rep uuid, p_note text)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE
  v_c customers%ROWTYPE;
  v_rep sales_reps%ROWTYPE;
  v_sales int; v_debts int; v_pays int; v_jugs numeric := 0;
  v_row record;
BEGIN
  SELECT * INTO v_c FROM customers WHERE id = p_customer FOR UPDATE;
  SELECT * INTO v_rep FROM sales_reps WHERE id = p_rep;
  IF v_c.id IS NULL OR v_rep.id IS NULL OR v_c.factory_id <> v_rep.factory_id THEN
    RAISE EXCEPTION 'Customer and marketer must be in the same factory';
  END IF;
  IF EXISTS (SELECT 1 FROM marketer_former_accounts WHERE customer_id = p_customer) THEN
    RETURN jsonb_build_object('already_moved', true);
  END IF;

  -- The record becomes the marketer's own (logged by trg_customers_log_marketer).
  PERFORM set_config('elim.reassign_reason', p_note, true);
  UPDATE customers
     SET sales_rep_id = p_rep, registered = false,
         removed_at = COALESCE(removed_at, now()), removed_by = COALESCE(removed_by, auth.uid()),
         removed_reason = COALESCE(removed_reason, p_note)
   WHERE id = p_customer;
  PERFORM set_config('elim.reassign_reason', '', true);

  -- History: the ownership stamps are fixed once written, so the stamping
  -- triggers are bypassed for this one move.
  ALTER TABLE public.sales DISABLE TRIGGER trg_sales_stamp_account_rep;
  UPDATE sales SET account_rep_id = p_rep WHERE customer_id = p_customer;
  GET DIAGNOSTICS v_sales = ROW_COUNT;
  ALTER TABLE public.sales ENABLE TRIGGER trg_sales_stamp_account_rep;

  ALTER TABLE public.debts DISABLE TRIGGER trg_debts_stamp_account_rep;
  UPDATE debts SET account_rep_id = p_rep
   WHERE customer_id = p_customer OR sale_id IN (SELECT id FROM sales WHERE customer_id = p_customer);
  GET DIAGNOSTICS v_debts = ROW_COUNT;
  ALTER TABLE public.debts ENABLE TRIGGER trg_debts_stamp_account_rep;

  ALTER TABLE public.payments_received DISABLE TRIGGER trg_payments_stamp_account_rep;
  UPDATE payments_received SET account_rep_id = p_rep
   WHERE customer_id = p_customer OR sale_id IN (SELECT id FROM sales WHERE customer_id = p_customer);
  GET DIAGNOSTICS v_pays = ROW_COUNT;
  ALTER TABLE public.payments_received ENABLE TRIGGER trg_payments_stamp_account_rep;

  -- Jugs held move across (container history is append-only).
  FOR v_row IN SELECT container_type_id, balance FROM container_balances
                WHERE holder_type = 'customer' AND holder_id = p_customer AND balance <> 0 LOOP
    IF v_row.balance > 0 THEN
      INSERT INTO container_movements(factory_id, container_type_id, from_type, from_id, to_type, to_id,
                                      quantity, source, reference, notes, created_by)
      VALUES (v_c.factory_id, v_row.container_type_id, 'customer', p_customer, 'sales_rep', p_rep,
              v_row.balance, 'merge', v_c.code, p_note, auth.uid());
    ELSE
      INSERT INTO container_movements(factory_id, container_type_id, from_type, from_id, to_type, to_id,
                                      quantity, source, reference, notes, created_by)
      VALUES (v_c.factory_id, v_row.container_type_id, 'sales_rep', p_rep, 'customer', p_customer,
              -v_row.balance, 'merge', v_c.code, p_note, auth.uid());
    END IF;
    v_jugs := v_jugs + v_row.balance;
  END LOOP;

  INSERT INTO marketer_former_accounts(customer_id, sales_rep_id, factory_id, note)
  VALUES (p_customer, p_rep, v_c.factory_id, p_note);

  INSERT INTO audit_logs(user_id, factory_id, action, entity, entity_id, old_value, new_value)
  VALUES (auth.uid(), v_c.factory_id, 'distributor_history_to_marketer', 'customers', p_customer::text,
          jsonb_build_object('customer', v_c.name, 'registered', v_c.registered, 'sales_rep_id', v_c.sales_rep_id),
          jsonb_build_object('sales_rep_id', p_rep, 'marketer', v_rep.full_name, 'sales', v_sales,
                             'debts', v_debts, 'payments', v_pays, 'jugs', v_jugs, 'reason', p_note));
  RETURN jsonb_build_object('sales', v_sales, 'debts', v_debts, 'payments', v_pays, 'jugs', v_jugs);
END;
$$;
REVOKE ALL ON FUNCTION public._move_distributor_to_marketer(uuid, uuid, text) FROM PUBLIC, anon, authenticated;

-- ------------------------------------------------- marketer account cards
-- As 20261203200000, plus: on a marketer's former distributor account the
-- money was paid straight to the factory -- it counts as handed in.
CREATE OR REPLACE FUNCTION public.rep_sales_account(p_rep uuid, p_from date DEFAULT NULL, p_to date DEFAULT NULL)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public AS $$
DECLARE
  v_uid uuid := auth.uid();
  v_count int; v_booked numeric; v_on_sales numeric;
  v_bf numeric; v_bf_out numeric; v_cash numeric;
  v_own_booked numeric; v_own_on_sales numeric; v_own_bf numeric; v_own_bf_out numeric;
  v_direct numeric;
BEGIN
  IF NOT (public.has_permission(v_uid, 'distribution'::module_key, 'view'::action_key)
          OR public.has_permission(v_uid, 'marketer-accounts'::module_key, 'view'::action_key)
          OR public.has_permission(v_uid, 'finance'::module_key, 'view'::action_key)
          OR public.has_permission(v_uid, 'payments'::module_key, 'view'::action_key)) THEN
    RAISE EXCEPTION 'Insufficient permissions';
  END IF;

  WITH s AS (
    SELECT x.id, x.grand_total,
           EXISTS (SELECT 1 FROM marketer_former_accounts f
                    WHERE f.customer_id = x.customer_id AND f.sales_rep_id = p_rep) AS own
      FROM sales x
     WHERE (x.account_rep_id = p_rep OR x.sales_rep_id = p_rep)
       AND x.status = 'posted' AND x.deleted_at IS NULL AND NOT COALESCE(x.is_pr, false)
       AND (p_from IS NULL OR x.sale_date >= p_from)
       AND (p_to   IS NULL OR x.sale_date <= p_to)
  )
  SELECT COUNT(*), COALESCE(SUM(s.grand_total), 0),
         COALESCE((SELECT SUM(d.outstanding) FROM debts d
                    WHERE d.sale_id IN (SELECT id FROM s) AND d.status <> 'paid'), 0),
         COALESCE(SUM(s.grand_total) FILTER (WHERE s.own), 0),
         COALESCE((SELECT SUM(d.outstanding) FROM debts d
                    WHERE d.sale_id IN (SELECT id FROM s WHERE s.own) AND d.status <> 'paid'), 0)
    INTO v_count, v_booked, v_on_sales, v_own_booked, v_own_on_sales
    FROM s;

  SELECT COALESCE(SUM(d.total_amount), 0),
         COALESCE(SUM(CASE WHEN d.status <> 'paid' THEN d.outstanding ELSE 0 END), 0),
         COALESCE(SUM(d.total_amount) FILTER (WHERE f.customer_id IS NOT NULL), 0),
         COALESCE(SUM(CASE WHEN d.status <> 'paid' THEN d.outstanding ELSE 0 END) FILTER (WHERE f.customer_id IS NOT NULL), 0)
    INTO v_bf, v_bf_out, v_own_bf, v_own_bf_out
    FROM debts d
    LEFT JOIN marketer_former_accounts f ON f.customer_id = d.customer_id AND f.sales_rep_id = p_rep
   WHERE d.sale_id IS NULL AND (d.account_rep_id = p_rep OR d.sales_rep_id = p_rep)
     AND (p_from IS NULL OR (d.created_at AT TIME ZONE 'Africa/Lagos')::date >= p_from)
     AND (p_to   IS NULL OR (d.created_at AT TIME ZONE 'Africa/Lagos')::date <= p_to);

  v_direct := (v_own_booked - v_own_on_sales) + (v_own_bf - v_own_bf_out);

  SELECT COALESCE(SUM(m.amount), 0) INTO v_cash
    FROM rep_remittances m
   WHERE m.sales_rep_id = p_rep
     AND (p_from IS NULL OR m.remittance_date >= p_from)
     AND (p_to   IS NULL OR m.remittance_date <= p_to);

  RETURN jsonb_build_object(
    'sales_count', v_count,
    'sales_booked', v_booked,
    'credit_on_sales', v_on_sales,
    'credit_bf', v_bf,
    'credit_bf_outstanding', v_bf_out,
    'paid_by_customers', (v_booked - v_on_sales) + (v_bf - v_bf_out),
    'credit_outstanding', v_on_sales + v_bf_out,
    'paid_to_factory', v_direct,
    'cash_remitted', v_cash + v_direct,
    'balance_owed', (v_booked - v_on_sales) + (v_bf - v_bf_out) - v_cash - v_direct
  );
END;
$$;
REVOKE ALL ON FUNCTION public.rep_sales_account(uuid, date, date) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.rep_sales_account(uuid, date, date) TO authenticated;

-- ------------------------------------------------- Courage and Sunday Obele
DO $$
DECLARE
  v_f uuid := (SELECT id FROM factories WHERE code = 'lugbe');
  v_p record;
  v_rep uuid; v_nrep int;
  v_cust uuid; v_ncust int;
  v_r jsonb;
BEGIN
  IF v_f IS NULL THEN RAISE NOTICE 'Skipped: no Lugbe factory'; RETURN; END IF;

  FOR v_p IN SELECT * FROM (VALUES ('Courage', '\mcourage\M'), ('Sunday Obele', '\mobele\M')) AS t(label, pattern) LOOP
    SELECT count(*), min(id::text)::uuid INTO v_nrep, v_rep FROM sales_reps
     WHERE factory_id = v_f AND kind = 'rep' AND full_name ~* v_p.pattern AND status = 'active';
    IF v_nrep <> 1 THEN
      RAISE NOTICE 'Skipped %: % active Lugbe marketers match -- run 20261204150000 first', v_p.label, v_nrep;
      CONTINUE;
    END IF;

    -- The old distributor record: not a customer of another marketer, not moved yet.
    SELECT count(*), min(c.id::text)::uuid INTO v_ncust, v_cust FROM customers c
     WHERE c.factory_id = v_f AND c.name ~* v_p.pattern
       AND (c.sales_rep_id IS NULL OR c.sales_rep_id = v_rep)
       AND NOT EXISTS (SELECT 1 FROM marketer_former_accounts f WHERE f.customer_id = c.id);
    IF v_ncust = 0 THEN
      RAISE NOTICE '%: no distributor record left to move -- already done', v_p.label;
      CONTINUE;
    ELSIF v_ncust > 1 THEN
      RAISE NOTICE 'Skipped %: % Lugbe customer records match (%) -- nothing changed', v_p.label, v_ncust,
        (SELECT string_agg(name || COALESCE(' / ' || code, ''), '; ') FROM customers c
          WHERE c.factory_id = v_f AND c.name ~* v_p.pattern AND (c.sales_rep_id IS NULL OR c.sales_rep_id = v_rep)
            AND NOT EXISTS (SELECT 1 FROM marketer_former_accounts f WHERE f.customer_id = c.id));
      CONTINUE;
    END IF;

    v_r := public._move_distributor_to_marketer(v_cust, v_rep,
             'Distributor account moved to the marketer (Lugbe, 2026-12-04)');
    RAISE NOTICE '%: moved to the marketer -- % invoice(s), % debt(s), % payment(s), % jug(s)',
      v_p.label, v_r->>'sales', v_r->>'debts', v_r->>'payments', v_r->>'jugs';
  END LOOP;
END $$;

NOTIFY pgrst, 'reload schema';
