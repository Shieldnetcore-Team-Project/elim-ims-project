-- ============================================================================
-- Kubwa Distributor/Office Delivery accounts: balances brought forward
-- ----------------------------------------------------------------------------
-- User (2026-12-04): "please add these as balance brought forward in kubwa"
-- -- the sheet "OUTSTANDING AS AT 28/10/26":
--   IC World 1,149,000 · Helth Trust 2,565,800 · H-Medix 9,490,950 ·
--   H-Medix 5,128,727.98 · Osmart 91,200 · Faxx 435,000 · Big Idea 371,400 ·
--   NAFDAC 460,000 · Ebeano 1,747,550 · Classic Supermarket 1,156,350 ·
--   AMCE Hospital 840,000 · MTN 1,296,845 · Next Cash and Carry 6,082,000 ·
--   MSF Spain 308,640 · MSF Holland 624,400 · Maravi 1,170,000
--                                                     Total 32,917,862.98
-- H-Medix is on the sheet twice with different amounts: both are loaded, as
-- two balances on H-Medix's account (14,619,677.98 in all). Every line is
-- dated 28 Oct 2026.
--
-- Same method as Lugbe's (20261204100000): each balance is one debt with no
-- invoice (sale_id NULL), an OPENING_BALANCE row on the customer's ledger
-- and the cached customers.outstanding_balance. Record payment clears it
-- like any other debt (oldest first).
--
-- Each sheet name is matched to a Kubwa customer by the names it is known
-- by (case, spaces and punctuation ignored) -- Kubwa's list has e.g.
-- "I C WORLD EMPORIA", "HEALTHTRUST PHARMACY", "FAXX STORES & TRADING LTD",
-- "AMCE", "Maravi Nigeria Limited", "MSF Holland in NIG LTD",
-- "M S F SPAIN IN NIGERIA LTD BY GUARANTEE" -- else the one customer whose
-- name contains it. A name that matches no customer, or several, is NOT
-- loaded (nothing is created, nothing guessed) and is listed under
-- "not_loaded" in the result; the rest load. Re-running adds nothing already loaded
-- (idempotency key on the ledger, one per sheet line), so once a missing
-- name is sorted out, running again loads just that one.
--
-- distributor_accounts() (Accounts › Distributor/Office Delivery): Kubwa now
-- counts these office-delivery balances brought forward too -- only debts
-- loaded as 'bbf-office-…', so Kubwa's marketers' customer balances
-- (20261102090000) are not pulled in. Lugbe is worked out as before.
--
-- Kubwa only (Lugbe is not read or written by section 2). Audit-logged.
-- Paste into the Supabase SQL Editor (choose "run without RLS" if asked).
-- ============================================================================

-- ============ 1. Distributor accounts count balances brought forward ============
CREATE OR REPLACE FUNCTION public.distributor_accounts(p_factory uuid)
RETURNS TABLE(customer_id uuid, name text, phone text, marketer text,
              invoices bigint, invoiced numeric, paid numeric, outstanding numeric,
              advance numeric, last_sale date)
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public AS $$
DECLARE
  -- Lugbe: every balance brought forward (unchanged, 20261204100000).
  v_bf boolean := EXISTS (SELECT 1 FROM factories WHERE id = p_factory AND code = 'lugbe');
BEGIN
  IF NOT (public.has_permission(auth.uid(), 'finance'::module_key, 'view'::action_key)
       OR public.has_permission(auth.uid(), 'distributor-accounts'::module_key, 'view'::action_key)) THEN
    RAISE EXCEPTION 'Insufficient permissions';
  END IF;

  RETURN QUERY
  SELECT c.id, c.name, c.phone, sr.full_name,
         COALESCE(t.n, 0),
         COALESCE(t.invoiced, 0) + COALESCE(bf.total, 0),
         COALESCE(t.paid, 0) + COALESCE(bf.paid, 0),
         COALESCE(t.outstanding, 0) + COALESCE(bf.outstanding, 0),
         COALESCE(c.credit_balance, 0)::numeric, t.last_sale
    FROM customers c
    LEFT JOIN sales_reps sr ON sr.id = c.sales_rep_id
    LEFT JOIN LATERAL (
      SELECT count(*) AS n,
             SUM(s.grand_total)::numeric AS invoiced,
             SUM(s.amount_paid + COALESCE(s.credit_applied, 0))::numeric AS paid,
             SUM(GREATEST(s.balance, 0))::numeric AS outstanding,
             MAX(s.sale_date)::date AS last_sale
        FROM sales s
       WHERE s.customer_id = c.id AND s.status = 'posted' AND s.deleted_at IS NULL
         AND NOT COALESCE(s.is_pr)
    ) t ON true
    -- Balances brought forward (debts with no invoice): every one in Lugbe;
    -- elsewhere only the office-delivery ones ('bbf-office-…').
    LEFT JOIN LATERAL (
      SELECT SUM(d.total_amount)::numeric AS total,
             SUM(d.amount_paid)::numeric AS paid,
             SUM(GREATEST(d.outstanding, 0))::numeric AS outstanding
        FROM debts d
       WHERE d.customer_id = c.id AND d.sale_id IS NULL
         AND (v_bf OR EXISTS (SELECT 1 FROM customer_account_transactions x
                               WHERE x.debt_id = d.id AND x.txn_type = 'OPENING_BALANCE'
                                 AND x.idempotency_key LIKE 'bbf-office-%'))
    ) bf ON true
   WHERE c.factory_id = p_factory AND c.registered
   ORDER BY COALESCE(t.outstanding, 0) + COALESCE(bf.outstanding, 0) DESC, c.name;
END;
$$;
REVOKE ALL ON FUNCTION public.distributor_accounts(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.distributor_accounts(uuid) TO authenticated;

-- ============ 2. The balances ============
CREATE OR REPLACE FUNCTION public._kubwa_office_delivery_bbf_20261204()
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE
  v_f uuid := (SELECT id FROM factories WHERE code = 'water');
  v_as_of constant date := DATE '2026-10-28';
  v_row record;
  v_norms text[];
  v_ids uuid[];
  v_n int;
  v_cust customers%ROWTYPE;
  v_key text;
  v_debt uuid;
  v_before numeric;
  v_count int := 0;
  v_total numeric := 0;
  v_lines jsonb := '[]'::jsonb;
  v_missing jsonb := '[]'::jsonb;
BEGIN
  IF v_f IS NULL THEN RAISE EXCEPTION 'Kubwa Factory not found -- nothing changed'; END IF;

  FOR v_row IN
    SELECT * FROM (VALUES
      ( 1, 'IC World',            ARRAY['IC World', 'I C World Emporia', 'I.C World', 'IC World Emporia'], 1149000.00),
      ( 2, 'Helth Trust',         ARRAY['Healthtrust Pharmacy', 'Health Trust', 'Helth Trust', 'Healthtrust',
                                        'Health Trust Pharmacy'],                                          2565800.00),
      ( 3, 'H-Medix',             ARRAY['H-Medix'],                                                       9490950.00),
      ( 4, 'H-Medix',             ARRAY['H-Medix'],                                                       5128727.98),
      ( 5, 'Osmart',              ARRAY['Osmart'],                                                          91200.00),
      ( 6, 'Faxx',                ARRAY['Faxx', 'Faxx Stores & Trading Ltd', 'Faxx Stores'],               435000.00),
      ( 7, 'Big Idea',            ARRAY['Big Idea'],                                                       371400.00),
      ( 8, 'NAFDAC',              ARRAY['NAFDAC'],                                                         460000.00),
      ( 9, 'Ebeano',              ARRAY['Ebeano'],                                                        1747550.00),
      (10, 'Classic Supermarket', ARRAY['Classic Supermarket'],                                           1156350.00),
      (11, 'AMCE Hospital',       ARRAY['AMCE Hospital', 'AMCE'],                                          840000.00),
      (12, 'MTN',                 ARRAY['MTN'],                                                           1296845.00),
      (13, 'Next Cash and Carry', ARRAY['Next Cash and Carry', 'Next Cash & Carry', 'Next Cash'],         6082000.00),
      (14, 'MSF Spain',           ARRAY['MSF Spain', 'M S F Spain in Nigeria Ltd by Guarantee'],                                                      308640.00),
      (15, 'MSF Holland',         ARRAY['MSF Holland', 'MSF Holland in NIG LTD', 'MSF Holland in Nigeria Ltd'],
                                                                                                           624400.00),
      (16, 'Maravi',              ARRAY['Maravi', 'Maravi Nigeria Limited', 'Maravi Nigeria Ltd'],        1170000.00)
    ) AS t(line, sheet, names, amount)
  LOOP
    v_key := 'bbf-office-kubwa-20261028-' || v_row.line;
    CONTINUE WHEN EXISTS (SELECT 1 FROM customer_account_transactions WHERE idempotency_key = v_key);

    -- The Kubwa customer: by any name it is known by, else the one whose
    -- name contains the sheet's.
    SELECT array_agg(lower(regexp_replace(x, '[^A-Za-z0-9]', '', 'g'))) INTO v_norms FROM unnest(v_row.names) x;
    SELECT array_agg(id ORDER BY registered DESC, created_at) INTO v_ids FROM customers
     WHERE factory_id = v_f AND removed_at IS NULL
       AND lower(regexp_replace(name, '[^A-Za-z0-9]', '', 'g')) = ANY(v_norms);
    IF v_ids IS NULL THEN
      SELECT array_agg(id) INTO v_ids FROM customers
       WHERE factory_id = v_f AND removed_at IS NULL
         AND lower(regexp_replace(name, '[^A-Za-z0-9]', '', 'g'))
             LIKE '%' || lower(regexp_replace(v_row.sheet, '[^A-Za-z0-9]', '', 'g')) || '%';
    END IF;
    v_n := COALESCE(array_length(v_ids, 1), 0);


    IF v_n <> 1 THEN
      v_missing := v_missing || jsonb_build_object(
        'sheet_name', v_row.sheet, 'amount', v_row.amount,
        'reason', CASE WHEN v_n = 0 THEN 'no Kubwa customer by this name'
                       ELSE v_n || ' Kubwa customers match' END,
        'similar', (SELECT string_agg(name, ', ' ORDER BY name) FROM customers
                     WHERE factory_id = v_f AND removed_at IS NULL
                       AND (id = ANY(COALESCE(v_ids, '{}'))
                            OR name ILIKE '%' || split_part(v_row.sheet, ' ', 1) || '%')));
      CONTINUE;
    END IF;

    SELECT * INTO v_cust FROM customers WHERE id = v_ids[1] FOR UPDATE;
    v_before := COALESCE(v_cust.outstanding_balance, 0);
    INSERT INTO debts(factory_id, customer_id, sale_id, total_amount, amount_paid, outstanding, status, created_at)
    VALUES (v_f, v_cust.id, NULL, v_row.amount, 0, v_row.amount, 'unpaid',
            (v_as_of::text || ' 12:00 Africa/Lagos')::timestamptz)
    RETURNING id INTO v_debt;
    UPDATE customers SET outstanding_balance = COALESCE(outstanding_balance, 0) + v_row.amount,
                         registered = true, updated_at = now()
     WHERE id = v_cust.id;
    PERFORM public._customer_ledger_post(
      v_f, v_cust.id, 'OPENING_BALANCE', 'balance_bf', v_debt, NULL, NULL, v_debt,
      0, 0, 0, 0, v_row.amount, NULL,
      'Balance brought forward (' || to_char(v_as_of, 'DD Mon YYYY') || ')',
      'Office delivery outstanding as at 28/10/26 (sheet of 4 Dec 2026)', NULL, v_key, NULL);

    INSERT INTO audit_logs(user_id, factory_id, action, entity, entity_id, new_value)
    VALUES (auth.uid(), v_f, 'office_delivery_balance_bf', 'customers', v_cust.id::text,
            jsonb_build_object('customer', v_cust.name, 'sheet_name', v_row.sheet, 'sheet_line', v_row.line,
                               'amount', v_row.amount, 'as_of', v_as_of, 'debt_id', v_debt));
    v_lines := v_lines || jsonb_build_object('customer', v_cust.name, 'brought_forward', v_row.amount,
                                             'owed_before', v_before, 'owes_now', v_before + v_row.amount);
    v_count := v_count + 1;
    v_total := v_total + v_row.amount;
  END LOOP;

  RAISE NOTICE 'Kubwa office deliveries: brought forward % balance(s), total %; not loaded: %',
    v_count, v_total, jsonb_array_length(v_missing);
  RETURN jsonb_build_object('balances', v_count, 'total', v_total,
                            'not_loaded', v_missing, 'lines', v_lines);
END;
$$;
REVOKE ALL ON FUNCTION public._kubwa_office_delivery_bbf_20261204() FROM PUBLIC, anon, authenticated;

SELECT public._kubwa_office_delivery_bbf_20261204() AS result;
