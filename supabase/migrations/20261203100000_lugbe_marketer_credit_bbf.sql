-- ============================================================================
-- Lugbe marketers' customers: credit outstanding brought forward (30 Nov 2026)
-- ----------------------------------------------------------------------------
-- User request (2026-12-03): "add these records as Balance brought forward to
-- all the customers under each marketer in the lugbe factory" -- the sheet
-- "Closing Outstanding as at 31st November 2026" (November has 30 days, so
-- the balances are dated 30 Nov 2026):
--   Ameh Samuel    Pharmacare 246,000 · Oseyi 125,000 · Alders Store 435,000
--                                                              =   806,000
--   Cheers Benson  Ollan B 103,000                             =   103,000
--                  (the sheet's total says 914,500; only Ollan B is listed)
--   Usman Stephen  First Place Mazie 235,000 · First Place Dunamis 212,000 ·
--                  Ahmed Store 173,000                         =   620,000
--   Obinna Kalu    Julius 22,500 · Spendless 23,800 · Fati Muhammed 2,450 ·
--                  Magret Abel 52,350 · Ufuoma Jennifer 22,200 =   123,300
--                  (the sheet's total says 123,000; the lines add to 123,300)
--   Ezra Daniel    Emmanuel Store 132,000 · Amala to real 238,250 = 370,250
--                                                     Grand total 2,022,550
--
-- Same method as Kubwa's 27 Oct load (20261102090000): each balance is one
-- debt with no invoice (sale_id NULL) on the marketer's account, an
-- OPENING_BALANCE row on the customer's ledger, and the cached
-- customers.outstanding_balance. Record payment clears it like any other debt.
--
-- Lugbe only: the marketers and customers are looked up in Lugbe Factory and
-- nothing in Kubwa is read or written. A customer is found by name (case,
-- spaces and punctuation ignored, this marketer's customers first); a missing
-- one is created under the marketer; one under another marketer (or none) is
-- put under this one (logged in customer_marketer_history). Re-running adds
-- nothing: each balance carries an idempotency key on the ledger.
--
-- Paste into the Supabase SQL Editor (choose "run without RLS" if asked).
-- ============================================================================

CREATE OR REPLACE FUNCTION public._lugbe_marketer_credit_bbf_20261130()
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE
  v_date date := DATE '2026-11-30';
  v_f uuid := (SELECT id FROM factories WHERE code = 'lugbe');
  v_row record;
  v_rep sales_reps%ROWTYPE;
  v_cust customers%ROWTYPE;
  v_norm text;
  v_key text;
  v_debt uuid;
  v_count int := 0;
  v_total numeric := 0;
  v_lines jsonb := '[]'::jsonb;
  v_before numeric;
BEGIN
  IF v_f IS NULL THEN
    RAISE EXCEPTION 'Lugbe Factory not found -- nothing changed';
  END IF;

  FOR v_row IN
    SELECT * FROM (VALUES
      ('Ameh Samuel',   'Pharmacare',          246000.00),
      ('Ameh Samuel',   'Oseyi',               125000.00),
      ('Ameh Samuel',   'Alders Store',        435000.00),
      ('Cheers Benson', 'Ollan B',             103000.00),
      ('Usman Stephen', 'First Place Mazie',   235000.00),
      ('Usman Stephen', 'First Place Dunamis', 212000.00),
      ('Usman Stephen', 'Ahmed Store',         173000.00),
      ('Obinna Kalu',   'Julius',               22500.00),
      ('Obinna Kalu',   'Spendless',            23800.00),
      ('Obinna Kalu',   'Fati Muhammed',         2450.00),
      ('Obinna Kalu',   'Magret Abel',          52350.00),
      ('Obinna Kalu',   'Ufuoma Jennifer',      22200.00),
      ('Ezra Daniel',   'Emmanuel Store',      132000.00),
      ('Ezra Daniel',   'Amala to real',       238250.00)
    ) AS t(marketer, customer, amount)
  LOOP
    -- The marketer, in Lugbe (added by 20261201170000).
    SELECT * INTO v_rep FROM sales_reps
     WHERE factory_id = v_f AND kind = 'rep'
       AND lower(regexp_replace(full_name, '[^A-Za-z0-9]', '', 'g'))
           = lower(regexp_replace(v_row.marketer, '[^A-Za-z0-9]', '', 'g'))
     ORDER BY (status = 'active') DESC, created_at LIMIT 1;
    IF v_rep.id IS NULL THEN
      RAISE EXCEPTION 'Marketer "%" not found in Lugbe Factory -- nothing changed', v_row.marketer;
    END IF;

    v_norm := lower(regexp_replace(v_row.customer, '[^A-Za-z0-9]', '', 'g'));
    v_key := 'bbf-20261130-' || v_rep.id || '-' || v_norm;
    CONTINUE WHEN EXISTS (SELECT 1 FROM customer_account_transactions WHERE idempotency_key = v_key);

    -- The customer, by name, in Lugbe only.
    v_cust := NULL;
    SELECT * INTO v_cust FROM customers
     WHERE factory_id = v_f AND removed_at IS NULL
       AND lower(regexp_replace(name, '[^A-Za-z0-9]', '', 'g')) = v_norm
     ORDER BY (sales_rep_id = v_rep.id) DESC NULLS LAST, registered DESC, created_at LIMIT 1;

    IF v_cust.id IS NULL THEN
      INSERT INTO customers(factory_id, name, sales_rep_id, registered, notes)
      VALUES (v_f, v_row.customer, v_rep.id, true,
              'Added with the credit outstanding brought forward on 30 Nov 2026')
      RETURNING * INTO v_cust;
    ELSIF v_cust.sales_rep_id IS DISTINCT FROM v_rep.id THEN
      PERFORM set_config('elim.reassign_reason', 'Closing outstanding sheet of 30 Nov 2026 lists them under ' || v_rep.full_name, true);
      UPDATE customers SET sales_rep_id = v_rep.id, registered = true, updated_at = now() WHERE id = v_cust.id;
      PERFORM set_config('elim.reassign_reason', '', true);
    END IF;

    SELECT COALESCE(outstanding_balance, 0) INTO v_before FROM customers WHERE id = v_cust.id FOR UPDATE;
    INSERT INTO debts(factory_id, customer_id, sale_id, sales_rep_id, total_amount, amount_paid, outstanding, status, created_at)
    VALUES (v_f, v_cust.id, NULL, v_rep.id, v_row.amount, 0, v_row.amount, 'unpaid', v_date::timestamptz)
    RETURNING id INTO v_debt;
    UPDATE customers SET outstanding_balance = COALESCE(outstanding_balance, 0) + v_row.amount, updated_at = now()
     WHERE id = v_cust.id;
    PERFORM public._customer_ledger_post(
      v_f, v_cust.id, 'OPENING_BALANCE', 'balance_bf', v_debt, NULL, NULL, v_debt,
      0, 0, 0, 0, v_row.amount, NULL,
      'Balance brought forward (' || v_rep.full_name || ', 30 Nov 2026)',
      'From the closing outstanding sheet as at 30/11/26', NULL, v_key, NULL);

    INSERT INTO audit_logs(user_id, factory_id, action, entity, entity_id, new_value)
    VALUES (auth.uid(), v_f, 'marketer_customer_balance_bf', 'customers', v_cust.id::text,
            jsonb_build_object('marketer', v_rep.full_name, 'customer', v_cust.name, 'amount', v_row.amount,
                               'as_of', v_date, 'debt_id', v_debt));
    v_lines := v_lines || jsonb_build_object('marketer', v_rep.full_name, 'customer', v_cust.name,
                                             'brought_forward', v_row.amount, 'owed_before', v_before,
                                             'owes_now', v_before + v_row.amount);
    v_count := v_count + 1;
    v_total := v_total + v_row.amount;
  END LOOP;
  RAISE NOTICE 'Lugbe: brought forward % customer balance(s), total %', v_count, v_total;
  RETURN jsonb_build_object('balances', v_count, 'total', v_total, 'lines', v_lines);
END;
$$;
REVOKE ALL ON FUNCTION public._lugbe_marketer_credit_bbf_20261130() FROM PUBLIC, anon, authenticated;

SELECT public._lugbe_marketer_credit_bbf_20261130() AS result;
