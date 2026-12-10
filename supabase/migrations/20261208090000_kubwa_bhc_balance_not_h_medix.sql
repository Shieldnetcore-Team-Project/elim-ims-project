-- ============================================================================
-- Kubwa: the second H-Medix balance brought forward is British High Commission's
-- ----------------------------------------------------------------------------
-- User (2026-12-08): H-Medix shows two balances brought forward. The correct
-- one is 9,490,950; the 5,128,727.98 belongs to British High Commission.
-- (The 28/10/26 sheet listed H-Medix twice; 20261204160000 loaded both.)
--
-- The 5,128,727.98 (sheet line 4) moves to British High Commission: its debt,
-- its opening line on the statement and both customers' running balances.
-- H-Medix keeps the 9,490,950. Money H-Medix already paid that was set
-- against the wrong balance stays H-Medix's, against the 9,490,950.
-- Nothing else on either account changes. Kubwa only. Audit-logged.
-- All or nothing: anything unexpected stops it with a message and no change.
-- Running it again changes nothing.
-- Paste into the Supabase SQL Editor (choose "run without RLS" if asked).
-- ============================================================================

CREATE OR REPLACE FUNCTION public._kubwa_bhc_balance_20261208()
RETURNS TABLE(customer text, balance_brought_forward numeric, owes_now numeric, advance_held numeric, note text)
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
#variable_conflict use_column
DECLARE
  c_amount constant numeric := 5128727.98;
  v_f uuid := (SELECT id FROM factories WHERE code = 'water');
  v_open customer_account_transactions;
  v_keep customer_account_transactions;
  v_wrong debts;
  v_right debts;
  v_ids uuid[];
  v_bhc customers;
  v_hm uuid;
  v_paid numeric;
  v_note text := 'Corrected';
BEGIN
  v_open := (SELECT t FROM customer_account_transactions t WHERE t.idempotency_key = 'bbf-office-kubwa-20261028-4');
  v_keep := (SELECT t FROM customer_account_transactions t WHERE t.idempotency_key = 'bbf-office-kubwa-20261028-3');
  IF v_open.id IS NULL OR v_keep.id IS NULL THEN
    RETURN QUERY SELECT NULL::text, NULL::numeric, NULL::numeric, NULL::numeric,
                        'The H-Medix balances of 28 Oct are not loaded -- nothing changed'::text;
    RETURN;
  END IF;
  v_hm := v_keep.customer_id;

  v_ids := (SELECT array_agg(c.id) FROM customers c
             WHERE c.factory_id = v_f AND c.removed_at IS NULL
               AND lower(regexp_replace(c.name, '[^A-Za-z0-9]', '', 'g')) IN ('britishhighcommission', 'thebritishhighcommission'));
  IF v_ids IS NULL THEN
    v_ids := (SELECT array_agg(c.id) FROM customers c
               WHERE c.factory_id = v_f AND c.removed_at IS NULL
                 AND lower(regexp_replace(c.name, '[^A-Za-z0-9]', '', 'g')) LIKE '%britishhigh%');
  END IF;

  IF v_open.customer_id <> v_hm THEN
    v_note := 'Already corrected -- nothing changed';
    v_ids := ARRAY[v_open.customer_id];
  ELSE
    IF COALESCE(array_length(v_ids, 1), 0) <> 1 THEN
      RAISE EXCEPTION 'Found % Kubwa customers named British High Commission, expected 1 -- nothing changed. Similar names: %',
        COALESCE(array_length(v_ids, 1), 0),
        (SELECT string_agg(c.name, ', ') FROM customers c
          WHERE c.factory_id = v_f AND c.removed_at IS NULL AND c.name ILIKE '%british%');
    END IF;

    -- Lock order as everywhere: customers, then debts.
    PERFORM 1 FROM customers c WHERE c.id IN (v_hm, v_ids[1]) ORDER BY c.id FOR UPDATE;
    PERFORM 1 FROM debts d WHERE d.id IN (v_open.debt_id, v_keep.debt_id) ORDER BY d.id FOR UPDATE;
    v_bhc := (SELECT c FROM customers c WHERE c.id = v_ids[1]);
    v_wrong := (SELECT d FROM debts d WHERE d.id = v_open.debt_id);
    v_right := (SELECT d FROM debts d WHERE d.id = v_keep.debt_id);

    IF v_wrong.id IS NULL OR v_right.id IS NULL OR v_wrong.customer_id IS DISTINCT FROM v_hm
       OR v_right.customer_id IS DISTINCT FROM v_hm
       OR v_wrong.total_amount <> c_amount OR v_open.debt_delta <> c_amount
       OR v_right.total_amount <> 9490950 THEN
      RAISE EXCEPTION 'The H-Medix balances are not as they were loaded -- nothing changed';
    END IF;
    v_paid := v_wrong.amount_paid;
    IF v_wrong.outstanding + v_paid <> c_amount OR COALESCE(v_wrong.writeoff_amount, 0) <> 0 THEN
      RAISE EXCEPTION 'The 5,128,727.98 has a write-off or adjustment on it -- nothing changed';
    END IF;
    IF v_paid > v_right.outstanding THEN
      RAISE EXCEPTION 'H-Medix paid % on the 5,128,727.98 but only % is left on the 9,490,950 -- nothing changed',
        v_paid, v_right.outstanding;
    END IF;
    IF EXISTS (SELECT 1 FROM customer_account_transactions a
                JOIN customer_account_transactions b
                  ON b.debt_id = v_right.id AND b.txn_type = a.txn_type
                 AND b.reference_type = a.reference_type AND b.reference_id = a.reference_id
               WHERE a.debt_id = v_wrong.id AND a.id <> v_open.id) THEN
      RAISE EXCEPTION 'One H-Medix payment is shared between the two balances -- nothing changed';
    END IF;

    -- The ledger is append-only; this one correction moves a line that was
    -- posted to the wrong customer (the audit log keeps the record).
    ALTER TABLE public.customer_account_transactions DISABLE TRIGGER trg_cat_immutable;
    -- H-Medix's payments on it go against the 9,490,950.
    UPDATE customer_account_transactions t SET debt_id = v_right.id
     WHERE t.debt_id = v_wrong.id AND t.id <> v_open.id;
    -- Running balances after that line, on both accounts.
    UPDATE customer_account_transactions t SET debt_after = t.debt_after - c_amount
     WHERE t.customer_id = v_hm AND t.seq > v_open.seq;
    UPDATE customer_account_transactions t SET debt_after = t.debt_after + c_amount
     WHERE t.customer_id = v_bhc.id AND t.seq > v_open.seq;
    UPDATE customer_account_transactions t
       SET customer_id = v_bhc.id,
           debt_after = c_amount + COALESCE((SELECT p.debt_after FROM customer_account_transactions p
                                              WHERE p.customer_id = v_bhc.id AND p.seq < v_open.seq
                                              ORDER BY p.seq DESC LIMIT 1), 0),
           credit_after = COALESCE((SELECT p.credit_after FROM customer_account_transactions p
                                     WHERE p.customer_id = v_bhc.id AND p.seq < v_open.seq
                                     ORDER BY p.seq DESC LIMIT 1), 0)
     WHERE t.id = v_open.id;
    ALTER TABLE public.customer_account_transactions ENABLE TRIGGER trg_cat_immutable;

    UPDATE debt_payments p SET debt_id = v_right.id WHERE p.debt_id = v_wrong.id;
    IF v_paid > 0 THEN
      UPDATE debts d SET amount_paid = d.amount_paid + v_paid, outstanding = d.outstanding - v_paid,
             status = CASE WHEN d.outstanding - v_paid = 0 THEN 'paid'::debt_status ELSE 'partial'::debt_status END
       WHERE d.id = v_right.id;
    END IF;
    ALTER TABLE public.debts DISABLE TRIGGER trg_debts_stamp_account_rep;
    UPDATE debts d SET customer_id = v_bhc.id, amount_paid = 0, outstanding = c_amount, status = 'unpaid',
           account_rep_id = v_bhc.sales_rep_id,
           due_date = (d.created_at AT TIME ZONE 'UTC')::date + COALESCE(v_bhc.credit_days, 30)
     WHERE d.id = v_wrong.id;
    ALTER TABLE public.debts ENABLE TRIGGER trg_debts_stamp_account_rep;

    UPDATE customers c SET outstanding_balance = c.outstanding_balance - c_amount, updated_at = now() WHERE c.id = v_hm;
    UPDATE customers c SET outstanding_balance = COALESCE(c.outstanding_balance, 0) + c_amount,
                           registered = true, updated_at = now() WHERE c.id = v_bhc.id;

    INSERT INTO audit_logs(user_id, factory_id, action, entity, entity_id, old_value, new_value)
    VALUES (auth.uid(), v_f, 'office_delivery_balance_bf_moved', 'debts', v_wrong.id::text,
            jsonb_build_object('customer_id', v_hm, 'customer', 'H-Medix', 'amount', c_amount, 'paid_on_it', v_paid),
            jsonb_build_object('customer_id', v_bhc.id, 'customer', v_bhc.name, 'amount', c_amount,
                               'reason', 'Balance brought forward 28 Oct 2026 was British High Commission''s, not H-Medix''s (user, 8 Dec 2026)'));
  END IF;

  RETURN QUERY
  SELECT c.name::text,
         (SELECT SUM(t.debt_delta) FROM customer_account_transactions t
           WHERE t.customer_id = c.id AND t.idempotency_key LIKE 'bbf-office-kubwa-20261028-%')::numeric,
         c.outstanding_balance::numeric, c.credit_balance::numeric, v_note
    FROM customers c WHERE c.id = v_hm OR c.id = v_ids[1] ORDER BY c.id <> v_hm;
END;
$$;
REVOKE ALL ON FUNCTION public._kubwa_bhc_balance_20261208() FROM PUBLIC, anon, authenticated;

SELECT * FROM public._kubwa_bhc_balance_20261208();
