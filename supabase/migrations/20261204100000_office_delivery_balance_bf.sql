-- ============================================================================
-- Lugbe Distributor/Office Delivery accounts: balances brought forward
-- ----------------------------------------------------------------------------
-- User (2026-12-04): "add this as balance brought forward to all these office
-- deliveries ... Kindly Update for Payment made":
--   Lugbe Depot 258,000 · Dunamis Restaurant 1,511,400 · Dunamis Welfare
--   108,800 · Dunamis Pastries 1,650,000 · Dunamis Bookshop 495,000 ·
--   Dunamis Hospitality 102,000 (listed twice on the sheet -- loaded once) ·
--   27/11/26 Dunamis Patmos 216,000 · 28/11/26 Dunamis Convention 12,134,000 ·
--   11/11/26 H-medix 5,995,100 · 30/10/26 Ebeano Lokgoma 3,943,150 ·
--   26/11/26 Ebeano Gudu 989,800 · 18/11/26 Ebeano Wuse 510,000 ·
--   27/8/26 IHVN 445,864 · 28/11/26 Multi-Facet 754,600 ·
--   10/11/26 Jomels 494,000 · 20/11/26 I.C World 1,060,000 ·
--   17/11/26 Next Cash 2,279,700                      Total 32,947,414
-- Undated lines are dated 30 Nov 2026 (the month-end close).
--
-- These are Lugbe's office deliveries: the names are Lugbe's customer list
-- of 1 Dec (20261201170000) -- Lugbe Depot, the Dunamis departments, the
-- three Ebeano branches. Lugbe only: Kubwa is not read or written.
--
-- Same method as the marketers' customer balances (20261102090000,
-- 20261203100000): each balance is one debt with no invoice (sale_id NULL),
-- an OPENING_BALANCE row on the customer's ledger and the cached
-- customers.outstanding_balance. Record payment then clears it like any other
-- debt (oldest first).
--
-- Each sheet name is matched to a Lugbe customer by the names it is known by
-- (case, spaces and punctuation ignored), e.g. Dunamis Welfare = "Welfare
-- Dept. Dunamis", Ebeano Lokgoma = "PRINCE EBEANO LOKO", IHVN = "IHVN H/Q";
-- else the one customer whose name contains it. A name that matches no
-- customer, or several, is NOT loaded and is listed under "not_loaded" in the
-- result (nothing is created, nothing guessed); the rest load. Re-running
-- adds nothing already loaded (idempotency key on the ledger), so once a
-- missing name is sorted out, running again loads just that one.
--
-- distributor_accounts() (Accounts › Distributor/Office Delivery) counts
-- these sale-less balances in Invoiced / Paid / Outstanding -- in Lugbe only;
-- Kubwa's figures are worked out exactly as before.
--
-- Paste into the Supabase SQL Editor (choose "run without RLS" if asked).
-- ============================================================================

-- ============ 1. Distributor accounts count balances brought forward (Lugbe) ============
CREATE OR REPLACE FUNCTION public.distributor_accounts(p_factory uuid)
RETURNS TABLE(customer_id uuid, name text, phone text, marketer text,
              invoices bigint, invoiced numeric, paid numeric, outstanding numeric,
              advance numeric, last_sale date)
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public AS $$
DECLARE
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
         AND NOT COALESCE(s.is_pr, false)
    ) t ON true
    -- Balances brought forward (debts with no invoice), Lugbe only.
    LEFT JOIN LATERAL (
      SELECT SUM(d.total_amount)::numeric AS total,
             SUM(d.amount_paid)::numeric AS paid,
             SUM(GREATEST(d.outstanding, 0))::numeric AS outstanding
        FROM debts d
       WHERE v_bf AND d.customer_id = c.id AND d.sale_id IS NULL
    ) bf ON true
   WHERE c.factory_id = p_factory AND c.registered
   ORDER BY COALESCE(t.outstanding, 0) + COALESCE(bf.outstanding, 0) DESC, c.name;
END;
$$;
REVOKE ALL ON FUNCTION public.distributor_accounts(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.distributor_accounts(uuid) TO authenticated;

-- ============ 2. The balances ============
CREATE OR REPLACE FUNCTION public._lugbe_office_delivery_bbf_20261204()
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE
  v_f uuid := (SELECT id FROM factories WHERE code = 'lugbe');
  v_row record;
  v_norms text[];
  v_ids uuid[];
  v_n int;
  v_cust customers%ROWTYPE;
  v_key text;
  v_debt uuid;
  v_before numeric;
  v_used uuid[] := '{}';
  v_count int := 0;
  v_total numeric := 0;
  v_lines jsonb := '[]'::jsonb;
  v_missing jsonb := '[]'::jsonb;
BEGIN
  IF v_f IS NULL THEN RAISE EXCEPTION 'Lugbe Factory not found -- nothing changed'; END IF;

  FOR v_row IN
    SELECT * FROM (VALUES
      ('Lugbe Depot',          ARRAY['Lugbe Depot'],                                  258000.00, DATE '2026-11-30'),
      ('Dunamis Restaurant',   ARRAY['Dunamis Restaurant'],                          1511400.00, DATE '2026-11-30'),
      ('Dunamis Welfare',      ARRAY['Dunamis Welfare', 'Welfare Dept. Dunamis'],     108800.00, DATE '2026-11-30'),
      ('Dunamis Pastries',     ARRAY['Dunamis Pastries'],                            1650000.00, DATE '2026-11-30'),
      ('Dunamis Bookshop',     ARRAY['Dunamis Bookshop'],                             495000.00, DATE '2026-11-30'),
      ('Dunamis Hospitality',  ARRAY['Dunamis Hospitality'],                          102000.00, DATE '2026-11-30'),
      ('Dunamis Patmos',       ARRAY['Dunamis Patmos', 'Dunamis Patmos Villa'],       216000.00, DATE '2026-11-27'),
      ('Dunamis Convention',   ARRAY['Dunamis Convention'],                         12134000.00, DATE '2026-11-28'),
      ('H-medix',              ARRAY['H-Medix'],                                     5995100.00, DATE '2026-11-11'),
      ('Ebeano Lokgoma',       ARRAY['Ebeano Lokgoma', 'Ebeano Lokogoma', 'Prince Ebeano Loko',
                                     'Prince Ebeano Lokogoma'],                      3943150.00, DATE '2026-10-30'),
      ('Ebeano Gudu',          ARRAY['Ebeano Gudu', 'Prince Ebeano Gudu'],            989800.00, DATE '2026-11-26'),
      ('Ebeano Wuse',          ARRAY['Ebeano Wuse', 'Prince Ebeano Wuse'],            510000.00, DATE '2026-11-18'),
      ('IHVN',                 ARRAY['IHVN', 'IHVN H/Q'],                             445864.00, DATE '2026-08-27'),
      ('Multi-Facet',          ARRAY['Multi-Facet'],                                  754600.00, DATE '2026-11-28'),
      ('Jomels',               ARRAY['Jomels', 'Jomels Store'],                       494000.00, DATE '2026-11-10'),
      ('I.C World',            ARRAY['I.C World'],                                   1060000.00, DATE '2026-11-20'),
      ('Next Cash',            ARRAY['Next Cash', 'Next Cash & Carry'],              2279700.00, DATE '2026-11-17')
    ) AS t(sheet, names, amount, as_of)
  LOOP
    -- The Lugbe customer: by any name it is known by, else the one whose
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
    IF v_n <> 1 OR v_ids[1] = ANY(v_used) THEN
      v_missing := v_missing || jsonb_build_object(
        'sheet_name', v_row.sheet, 'amount', v_row.amount,
        'reason', CASE WHEN v_n = 0 THEN 'no Lugbe customer by this name'
                       WHEN v_n > 1 THEN v_n || ' Lugbe customers match'
                       ELSE 'same customer as another line' END,
        'similar', (SELECT string_agg(name, ', ' ORDER BY name) FROM customers
                     WHERE factory_id = v_f AND removed_at IS NULL
                       AND (id = ANY(COALESCE(v_ids, '{}'))
                            OR name ILIKE split_part(v_row.sheet, ' ', 1) || '%'
                            OR name ILIKE '%' || split_part(v_row.sheet, ' ', 1) || '%')));
      CONTINUE;
    END IF;
    v_used := v_used || v_ids[1];

    SELECT * INTO v_cust FROM customers WHERE id = v_ids[1] FOR UPDATE;
    v_key := 'bbf-office-' || v_cust.id || '-' || v_row.as_of;
    CONTINUE WHEN EXISTS (SELECT 1 FROM customer_account_transactions WHERE idempotency_key = v_key);

    v_before := COALESCE(v_cust.outstanding_balance, 0);
    INSERT INTO debts(factory_id, customer_id, sale_id, total_amount, amount_paid, outstanding, status, created_at)
    VALUES (v_f, v_cust.id, NULL, v_row.amount, 0, v_row.amount, 'unpaid',
            (v_row.as_of::text || ' 12:00 Africa/Lagos')::timestamptz)
    RETURNING id INTO v_debt;
    UPDATE customers SET outstanding_balance = COALESCE(outstanding_balance, 0) + v_row.amount,
                         registered = true, updated_at = now()
     WHERE id = v_cust.id;
    PERFORM public._customer_ledger_post(
      v_f, v_cust.id, 'OPENING_BALANCE', 'balance_bf', v_debt, NULL, NULL, v_debt,
      0, 0, 0, 0, v_row.amount, NULL,
      'Balance brought forward (' || to_char(v_row.as_of, 'DD Mon YYYY') || ')',
      'Office delivery outstanding sheet of 4 Dec 2026', NULL, v_key, NULL);

    INSERT INTO audit_logs(user_id, factory_id, action, entity, entity_id, new_value)
    VALUES (auth.uid(), v_f, 'office_delivery_balance_bf', 'customers', v_cust.id::text,
            jsonb_build_object('customer', v_cust.name, 'sheet_name', v_row.sheet, 'amount', v_row.amount,
                               'as_of', v_row.as_of, 'debt_id', v_debt));
    v_lines := v_lines || jsonb_build_object('customer', v_cust.name, 'as_of', v_row.as_of,
                                             'brought_forward', v_row.amount, 'owed_before', v_before,
                                             'owes_now', v_before + v_row.amount);
    v_count := v_count + 1;
    v_total := v_total + v_row.amount;
  END LOOP;

  RAISE NOTICE 'Lugbe office deliveries: brought forward % balance(s), total %; not loaded: %',
    v_count, v_total, jsonb_array_length(v_missing);
  RETURN jsonb_build_object('balances', v_count, 'total', v_total,
                            'not_loaded', v_missing, 'lines', v_lines);
END;
$$;
REVOKE ALL ON FUNCTION public._lugbe_office_delivery_bbf_20261204() FROM PUBLIC, anon, authenticated;

SELECT public._lugbe_office_delivery_bbf_20261204() AS result;
