-- ============================================================================
-- Lugbe marketers: customers' credit brought forward set to the November sheet
-- ----------------------------------------------------------------------------
-- User (2026-12-10): the accountant's November sheets per marketer (daily
-- sales / credit / cash / recovered / remitted, ending with NEW BAL on 30 Nov)
-- are the correct records: "update the marketers records as at yesterday's
-- postings (9 Dec) so ... returns and payments going forward will tally".
--
-- The 30 Nov closing credit on the sheet vs what 20261203100000 loaded:
--   Ameh Samuel    803,000  loaded 806,000  -3,000  Oseyi 125,000 -> 122,000
--                                                  (user's choice; Alders Store had
--                                                  already paid its 435,000 in full)
--   Cheers Benson  151,400  loaded 103,000 +48,400  new line, customer to be named
--   Usman Stephen  627,950  loaded 620,000  +7,950  new line, customer to be named
--   Obinna Kalu    124,200  loaded 123,300    +900  new line, customer to be named
--   Ezra Daniel    370,750  loaded 370,250    +500  Emmanuel Store 132,000 -> 132,500
--                                                  (the 24 Nov credit sale)
--   Courage Omohan, Sunday Obele: 0 on the sheet and 0 in the system.
--   Emmanuel Matthew, Godwin, Malla Ovye: 0 at 30 Nov (no Lugbe balance).
--   Total customers' credit b/f 2,022,550 -> 2,077,300.
--
-- Corrections to an existing balance change that debt (total and what is
-- still owed; payments already made on it stay) and post a DEBIT_/
-- CREDIT_ADJUSTMENT on the customer's ledger. A new line is a debt with no
-- invoice dated 30 Nov 2026 on the marketer's account, with an
-- OPENING_BALANCE row, on a customer "<Marketer> - Nov b/f (customer to be
-- named)" under that marketer. Accounts records payment against it as for
-- any customer, and can rename it once the customer is known.
-- The marketer's "Balance owed by rep" does not move (credit b/f and credit
-- outstanding change by the same amount); December's postings, sales,
-- returns and remittances are not touched.
--
-- Lugbe only. All or nothing: anything unexpected stops it with a message
-- and no change. Running it again changes nothing. Audit-logged.
-- The result lists each Lugbe marketer's figures as at 9 Dec 2026.
-- Paste into the Supabase SQL Editor (choose "run without RLS" if asked).
-- ============================================================================

CREATE OR REPLACE FUNCTION public._lugbe_marketer_bbf_nov_sheet_20261209()
RETURNS TABLE(marketer text, credit_bf_30_nov numeric, credit_bf_still_owed numeric,
              sales_1_to_9_dec numeric, credit_on_dec_sales numeric, remitted_1_to_9_dec numeric,
              note text)
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
#variable_conflict use_column
DECLARE
  v_f uuid := (SELECT id FROM factories WHERE code = 'lugbe');
  v_date timestamptz := (DATE '2026-11-30')::timestamptz;
  v_row record;
  v_rep sales_reps%ROWTYPE;
  v_cust customers%ROWTYPE;
  v_debt debts%ROWTYPE;
  v_debt_id uuid;
  v_norm text;
  v_key text;
  v_name text;
  v_changed int := 0;
BEGIN
  IF v_f IS NULL THEN
    RAISE EXCEPTION 'Lugbe Factory not found -- nothing changed';
  END IF;

  FOR v_row IN
    SELECT * FROM (VALUES
      ('Ameh Samuel',   'Oseyi',           -3000.00),
      ('Ezra Daniel',   'Emmanuel Store',    500.00),
      ('Cheers Benson', NULL,              48400.00),
      ('Usman Stephen', NULL,               7950.00),
      ('Obinna Kalu',   NULL,                900.00)
    ) AS t(marketer, customer, delta)
  LOOP
    v_rep := NULL;
    SELECT * INTO v_rep FROM sales_reps r
     WHERE r.factory_id = v_f AND r.kind = 'rep'
       AND lower(regexp_replace(r.full_name, '[^A-Za-z0-9]', '', 'g'))
           = lower(regexp_replace(v_row.marketer, '[^A-Za-z0-9]', '', 'g'))
     ORDER BY (r.status = 'active') DESC, r.created_at LIMIT 1;
    IF v_rep.id IS NULL THEN
      RAISE EXCEPTION 'Marketer "%" not found in Lugbe Factory -- nothing changed', v_row.marketer;
    END IF;

    IF v_row.customer IS NOT NULL THEN
      -- ---- correct a balance loaded on 3 Dec
      v_norm := lower(regexp_replace(v_row.customer, '[^A-Za-z0-9]', '', 'g'));
      v_key := 'bbf-20261130-adj-20261209-' || v_rep.id || '-' || v_norm;
      CONTINUE WHEN EXISTS (SELECT 1 FROM customer_account_transactions t WHERE t.idempotency_key = v_key);

      v_debt_id := (SELECT t.debt_id FROM customer_account_transactions t
                     WHERE t.idempotency_key = 'bbf-20261130-' || v_rep.id || '-' || v_norm);
      IF v_debt_id IS NULL THEN
        RAISE EXCEPTION 'The 30 Nov balance of % (%) is not loaded -- run 20261203100000 first; nothing changed',
          v_row.customer, v_rep.full_name;
      END IF;
      v_debt := NULL;
      SELECT * INTO v_debt FROM debts d WHERE d.id = v_debt_id;
      IF v_debt.id IS NULL THEN
        RAISE EXCEPTION 'The 30 Nov balance of % (%) no longer exists -- nothing changed', v_row.customer, v_rep.full_name;
      END IF;
      -- Lock order as everywhere: customer, then debt.
      PERFORM 1 FROM customers c WHERE c.id = v_debt.customer_id FOR UPDATE;
      SELECT * INTO v_debt FROM debts d WHERE d.id = v_debt_id FOR UPDATE;
      IF v_debt.outstanding + v_row.delta < 0 THEN
        RAISE EXCEPTION '% has already paid more than the corrected balance (still owes %, correction %) -- nothing changed',
          v_row.customer, v_debt.outstanding, v_row.delta;
      END IF;

      UPDATE debts d
         SET total_amount = d.total_amount + v_row.delta,
             outstanding = d.outstanding + v_row.delta,
             status = CASE WHEN d.outstanding + v_row.delta = 0 THEN 'paid'::debt_status
                           WHEN d.amount_paid > 0 THEN 'partial'::debt_status
                           ELSE 'unpaid'::debt_status END,
             updated_at = now()
       WHERE d.id = v_debt.id;
      UPDATE customers c SET outstanding_balance = GREATEST(COALESCE(c.outstanding_balance, 0) + v_row.delta, 0),
                             updated_at = now()
       WHERE c.id = v_debt.customer_id;
      PERFORM public._customer_ledger_post(
        v_f, v_debt.customer_id,
        CASE WHEN v_row.delta < 0 THEN 'CREDIT_ADJUSTMENT' ELSE 'DEBIT_ADJUSTMENT' END,
        'balance_bf_adjustment', v_debt.id, NULL, NULL, v_debt.id,
        0, 0, 0, 0, v_row.delta, NULL,
        'Balance brought forward 30 Nov 2026 corrected to ' || to_char(v_debt.total_amount + v_row.delta, 'FM999,999,990.00')
          || ' (' || v_rep.full_name || ')',
        'Accountant''s November sheet (user, 10 Dec 2026)', NULL, v_key, auth.uid());

      INSERT INTO audit_logs(user_id, factory_id, action, entity, entity_id, old_value, new_value)
      VALUES (auth.uid(), v_f, 'marketer_customer_balance_bf_corrected', 'debts', v_debt.id::text,
              jsonb_build_object('marketer', v_rep.full_name, 'customer', v_row.customer,
                                 'total', v_debt.total_amount, 'outstanding', v_debt.outstanding),
              jsonb_build_object('marketer', v_rep.full_name, 'customer', v_row.customer,
                                 'total', v_debt.total_amount + v_row.delta,
                                 'outstanding', v_debt.outstanding + v_row.delta,
                                 'reason', 'Accountant''s November sheet, 30 Nov closing credit'));
    ELSE
      -- ---- the rest of the marketer's 30 Nov credit, customer not named yet
      v_key := 'bbf-20261130-nov-sheet-' || v_rep.id;
      CONTINUE WHEN EXISTS (SELECT 1 FROM customer_account_transactions t WHERE t.idempotency_key = v_key);

      v_name := v_rep.full_name || ' - Nov b/f (customer to be named)';
      v_cust := NULL;
      SELECT * INTO v_cust FROM customers c
       WHERE c.factory_id = v_f AND c.removed_at IS NULL
         AND lower(regexp_replace(c.name, '[^A-Za-z0-9]', '', 'g')) = lower(regexp_replace(v_name, '[^A-Za-z0-9]', '', 'g'))
       ORDER BY c.created_at LIMIT 1;
      IF v_cust.id IS NULL THEN
        INSERT INTO customers(factory_id, name, sales_rep_id, registered, notes)
        VALUES (v_f, v_name, v_rep.id, true,
                'Part of ' || v_rep.full_name || '''s customers'' credit at 30 Nov 2026 (accountant''s November sheet) '
                || 'not yet put on a named customer')
        RETURNING * INTO v_cust;
      END IF;
      PERFORM 1 FROM customers c WHERE c.id = v_cust.id FOR UPDATE;

      INSERT INTO debts(factory_id, customer_id, sale_id, sales_rep_id, total_amount, amount_paid, outstanding, status, created_at)
      VALUES (v_f, v_cust.id, NULL, v_rep.id, v_row.delta, 0, v_row.delta, 'unpaid', v_date)
      RETURNING id INTO v_debt_id;
      UPDATE customers c SET outstanding_balance = COALESCE(c.outstanding_balance, 0) + v_row.delta, updated_at = now()
       WHERE c.id = v_cust.id;
      PERFORM public._customer_ledger_post(
        v_f, v_cust.id, 'OPENING_BALANCE', 'balance_bf', v_debt_id, NULL, NULL, v_debt_id,
        0, 0, 0, 0, v_row.delta, NULL,
        'Balance brought forward (' || v_rep.full_name || ', 30 Nov 2026)',
        'Accountant''s November sheet: 30 Nov closing credit not on a named customer', NULL, v_key, auth.uid());

      INSERT INTO audit_logs(user_id, factory_id, action, entity, entity_id, new_value)
      VALUES (auth.uid(), v_f, 'marketer_customer_balance_bf', 'customers', v_cust.id::text,
              jsonb_build_object('marketer', v_rep.full_name, 'customer', v_cust.name, 'amount', v_row.delta,
                                 'as_of', DATE '2026-11-30', 'debt_id', v_debt_id,
                                 'reason', 'Accountant''s November sheet, 30 Nov closing credit'));
    END IF;
    v_changed := v_changed + 1;
  END LOOP;

  -- Each Lugbe marketer as at 9 Dec 2026 (same rules as the account cards).
  RETURN QUERY
  SELECT r.full_name::text,
         COALESCE((SELECT SUM(d.total_amount) FROM debts d
                    WHERE d.sale_id IS NULL AND (d.account_rep_id = r.id OR d.sales_rep_id = r.id)
                      AND (d.created_at AT TIME ZONE 'Africa/Lagos')::date <= DATE '2026-11-30'), 0)::numeric,
         COALESCE((SELECT SUM(d.outstanding) FROM debts d
                    WHERE d.sale_id IS NULL AND (d.account_rep_id = r.id OR d.sales_rep_id = r.id)
                      AND d.status <> 'paid'
                      AND (d.created_at AT TIME ZONE 'Africa/Lagos')::date <= DATE '2026-11-30'), 0)::numeric,
         COALESCE((SELECT SUM(s.grand_total) FROM sales s
                    WHERE (s.account_rep_id = r.id OR s.sales_rep_id = r.id)
                      AND s.status = 'posted' AND s.deleted_at IS NULL AND NOT COALESCE(s.is_pr, false)
                      AND s.sale_date BETWEEN DATE '2026-12-01' AND DATE '2026-12-09'), 0)::numeric,
         COALESCE((SELECT SUM(d.outstanding) FROM debts d JOIN sales s ON s.id = d.sale_id
                    WHERE (s.account_rep_id = r.id OR s.sales_rep_id = r.id)
                      AND s.status = 'posted' AND s.deleted_at IS NULL AND NOT COALESCE(s.is_pr, false)
                      AND s.sale_date BETWEEN DATE '2026-12-01' AND DATE '2026-12-09'
                      AND d.status <> 'paid'), 0)::numeric,
         COALESCE((SELECT SUM(m.amount) FROM rep_remittances m
                    WHERE m.sales_rep_id = r.id
                      AND m.remittance_date BETWEEN DATE '2026-12-01' AND DATE '2026-12-09'), 0)::numeric,
         CASE WHEN v_changed > 0 THEN 'Corrected' ELSE 'Already corrected -- nothing changed' END
    FROM sales_reps r
   WHERE r.factory_id = v_f AND r.kind = 'rep' AND r.status = 'active'
   ORDER BY r.full_name;
END;
$$;
REVOKE ALL ON FUNCTION public._lugbe_marketer_bbf_nov_sheet_20261209() FROM PUBLIC, anon, authenticated;

SELECT * FROM public._lugbe_marketer_bbf_nov_sheet_20261209();
