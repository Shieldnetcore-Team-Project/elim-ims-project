-- ============================================================================
-- Acceptance tests: Jos factory module (20261129100000_jos_factory_module.sql)
-- Store -> Production -> Store -> Sales -> Accounting, access control and
-- factory isolation. Jos starts empty; every figure below is posted here.
-- ============================================================================

INSERT INTO auth.users(id, email) VALUES
  ('a1000000-0000-0000-0000-0000000000a1', 'admin@jos'),
  ('a1000000-0000-0000-0000-0000000000b1', 'store@jos'),
  ('a1000000-0000-0000-0000-0000000000c1', 'prod@jos'),
  ('a1000000-0000-0000-0000-0000000000d1', 'sales@jos'),
  ('a1000000-0000-0000-0000-0000000000e1', 'acct@jos'),
  ('a1000000-0000-0000-0000-0000000000f1', 'kubwa@staff');
INSERT INTO profiles(id, email, full_name, status, active_factory_id) VALUES
  ('a1000000-0000-0000-0000-0000000000a1', 'admin@jos', 'Jos Admin', 'active', (SELECT id FROM factories WHERE code = 'water')),
  ('a1000000-0000-0000-0000-0000000000b1', 'store@jos', 'Jos Store', 'active', (SELECT id FROM factories WHERE code = 'jos')),
  ('a1000000-0000-0000-0000-0000000000c1', 'prod@jos', 'Jos Prod', 'active', (SELECT id FROM factories WHERE code = 'jos')),
  ('a1000000-0000-0000-0000-0000000000d1', 'sales@jos', 'Jos Sales', 'active', (SELECT id FROM factories WHERE code = 'jos')),
  ('a1000000-0000-0000-0000-0000000000e1', 'acct@jos', 'Jos Acct', 'active', (SELECT id FROM factories WHERE code = 'jos')),
  ('a1000000-0000-0000-0000-0000000000f1', 'kubwa@staff', 'Kubwa Staff', 'active', (SELECT id FROM factories WHERE code = 'water'))
ON CONFLICT (id) DO UPDATE SET status = EXCLUDED.status, active_factory_id = EXCLUDED.active_factory_id;
INSERT INTO user_roles(user_id, role, factory_id) VALUES
  ('a1000000-0000-0000-0000-0000000000a1', 'super_admin', NULL),
  ('a1000000-0000-0000-0000-0000000000f1', 'accountant', (SELECT id FROM factories WHERE code = 'water'))
ON CONFLICT DO NOTHING;

CREATE OR REPLACE FUNCTION pg_temp.check(p_ok boolean, p_msg text) RETURNS void LANGUAGE plpgsql AS $$
BEGIN IF p_ok IS NOT TRUE THEN RAISE EXCEPTION 'ASSERTION FAILED: %', p_msg; END IF; END;
$$;
CREATE OR REPLACE FUNCTION pg_temp.as_user(p uuid) RETURNS void LANGUAGE sql AS $$
  SELECT set_config('test.uid', p::text, false);
$$;
CREATE OR REPLACE FUNCTION pg_temp.fails(p_sql text) RETURNS boolean LANGUAGE plpgsql AS $$
BEGIN EXECUTE p_sql; RETURN false; EXCEPTION WHEN OTHERS THEN RETURN true; END;
$$;

-- @@ Test 1: Jos exists; only Admin can grant; Kubwa staff are locked out
DO $$
DECLARE f uuid := public.jos_factory_id();
BEGIN
  PERFORM pg_temp.check(f IS NOT NULL, 'jos factory row');
  PERFORM pg_temp.as_user('a1000000-0000-0000-0000-0000000000f1');
  PERFORM pg_temp.check(NOT public.jos_can(auth.uid(), f, NULL, false), 'kubwa staff cannot open jos');
  PERFORM pg_temp.check(pg_temp.fails(format('SELECT public.jos_set_dept_access(%L, %L, true)', 'a1000000-0000-0000-0000-0000000000f1', 'sales')),
    'non-admin cannot grant');
  PERFORM pg_temp.check(pg_temp.fails(format('SELECT public.jos_dashboard(%L)', f)), 'kubwa staff dashboard refused');

  PERFORM pg_temp.as_user('a1000000-0000-0000-0000-0000000000a1');
  PERFORM pg_temp.check(public.jos_can(auth.uid(), f, 'accounting', true), 'admin has everything');
  PERFORM public.jos_set_dept_access('a1000000-0000-0000-0000-0000000000b1', 'store', true);
  PERFORM public.jos_set_dept_access('a1000000-0000-0000-0000-0000000000c1', 'production', true);
  PERFORM public.jos_set_dept_access('a1000000-0000-0000-0000-0000000000d1', 'sales', true);
  PERFORM public.jos_set_dept_access('a1000000-0000-0000-0000-0000000000e1', 'accounting', true);
  PERFORM pg_temp.check((SELECT count(*) FROM audit_logs WHERE factory_id = f AND action = 'jos_grant') = 4, 'grants audited');
  -- A grant to someone whose home is Kubwa also opens Jos for them.
  PERFORM public.jos_set_dept_access('a1000000-0000-0000-0000-0000000000f1', 'sales', true, false);
  PERFORM pg_temp.check(EXISTS (SELECT 1 FROM factory_access WHERE user_id = 'a1000000-0000-0000-0000-0000000000f1' AND factory_id = f), 'factory access added');
  PERFORM public.jos_set_dept_access('a1000000-0000-0000-0000-0000000000f1', 'sales', false);
  DELETE FROM factory_access WHERE user_id = 'a1000000-0000-0000-0000-0000000000f1';
  PERFORM pg_temp.check(NOT public.jos_can('a1000000-0000-0000-0000-0000000000f1', f, 'sales', false), 'revoked');
  -- Departments don't leak into each other.
  PERFORM pg_temp.check(NOT public.jos_can('a1000000-0000-0000-0000-0000000000b1', f, 'sales', false), 'store cannot read sales');
  -- jos_can never answers yes for another factory.
  PERFORM pg_temp.check(NOT public.jos_can('a1000000-0000-0000-0000-0000000000a1', (SELECT id FROM factories WHERE code = 'water'), 'store', false),
    'jos_can is jos only');
END $$;

-- @@ Test 2: full flow store -> production -> store -> sales -> accounting
DO $$
DECLARE f uuid := public.jos_factory_id(); v_pre uuid; v_cap uuid; v_bottle uuid; v_req uuid; v_run uuid;
        v_cust uuid; v_sale uuid; v_sale2 uuid; v_line uuid; v_pay uuid; v_cat uuid; d jsonb;
BEGIN
  PERFORM pg_temp.as_user('a1000000-0000-0000-0000-0000000000b1');
  v_pre := public.jos_save_item(f, NULL, 'raw', 'Preform 50cl', 'Piece', 20, 0, 100);
  v_cap := public.jos_save_item(f, NULL, 'packaging', 'Cap', 'Piece', 2, 0, 100);
  v_bottle := public.jos_save_item(f, NULL, 'finished', 'Jos 50cl Pack', 'Pack', 0, 1500, 10);
  PERFORM public.jos_receive_stock(f, current_date, 'Jos Supplier', 'INV-1', NULL,
    jsonb_build_array(jsonb_build_object('item_id', v_pre, 'qty', 1000, 'unit_cost', 20),
                      jsonb_build_object('item_id', v_cap, 'qty', 1000, 'unit_cost', 2)));
  PERFORM pg_temp.check(public.jos_balance(v_pre, 'store') = 1000, 'received 1000 preforms');
  PERFORM pg_temp.check(pg_temp.fails(format('SELECT public.jos_receive_stock(%L, current_date, %L, NULL, NULL, %L::jsonb)',
    f, 'X', jsonb_build_array(jsonb_build_object('item_id', v_bottle, 'qty', 5)))), 'finished goods not received from suppliers');

  -- Production requests; Store approves less and issues.
  PERFORM pg_temp.as_user('a1000000-0000-0000-0000-0000000000c1');
  PERFORM pg_temp.check(pg_temp.fails(format('SELECT public.jos_receive_stock(%L, current_date, %L, NULL, NULL, %L::jsonb)',
    f, 'X', jsonb_build_array(jsonb_build_object('item_id', v_pre, 'qty', 5)))), 'production cannot receive stock');
  v_req := public.jos_request_materials(f, current_date, 'morning', 'Run 1',
    jsonb_build_array(jsonb_build_object('item_id', v_pre, 'qty', 600), jsonb_build_object('item_id', v_cap, 'qty', 600)));
  PERFORM pg_temp.check(pg_temp.fails(format('SELECT public.jos_issue_request(%L)', v_req)), 'production cannot issue');
  PERFORM pg_temp.as_user('a1000000-0000-0000-0000-0000000000b1');
  PERFORM pg_temp.check(pg_temp.fails(format('SELECT public.jos_issue_request(%L)', v_req)), 'cannot issue before approval');
  PERFORM public.jos_decide_request(v_req, true, NULL, jsonb_build_array(jsonb_build_object(
    'line_id', (SELECT id FROM jos_material_request_lines WHERE request_id = v_req AND item_id = v_pre), 'qty', 500)));
  PERFORM public.jos_issue_request(v_req);
  PERFORM pg_temp.check(pg_temp.fails(format('SELECT public.jos_issue_request(%L)', v_req)), 'cannot issue twice');
  PERFORM pg_temp.check(public.jos_balance(v_pre, 'store') = 500 AND public.jos_balance(v_pre, 'production') = 500, 'issued 500');
  PERFORM pg_temp.check(public.jos_balance(v_cap, 'production') = 600, 'issued 600 caps');

  -- Production records output; can't consume more than it holds.
  PERFORM pg_temp.as_user('a1000000-0000-0000-0000-0000000000c1');
  PERFORM pg_temp.check(pg_temp.fails(format('SELECT public.jos_submit_production(%L, current_date, %L, %L, 10, 0, 0, NULL, NULL, %L::jsonb)',
    f, 'morning', v_bottle, jsonb_build_array(jsonb_build_object('item_id', v_pre, 'qty', 501)))), 'over-consumption refused');
  v_run := public.jos_submit_production(f, current_date, 'morning', v_bottle, 40, 2, 1, 'Leaks', NULL,
    jsonb_build_array(jsonb_build_object('item_id', v_pre, 'qty', 480), jsonb_build_object('item_id', v_cap, 'qty', 480)));
  PERFORM pg_temp.check(public.jos_balance(v_pre, 'production') = 20, 'consumed 480');
  PERFORM pg_temp.check(pg_temp.fails(format('SELECT public.jos_transfer_finished(%L, 10)', v_run)), 'no transfer before verify');
  PERFORM pg_temp.check(pg_temp.fails(format('SELECT public.jos_verify_production(%L, true, NULL)', v_run)), 'production cannot verify itself');
  PERFORM public.jos_return_materials(f, current_date, v_pre, 20, 'Unused');
  PERFORM pg_temp.check(public.jos_balance(v_pre, 'production') = 0 AND public.jos_balance(v_pre, 'store') = 520, 'returned unused');

  PERFORM pg_temp.as_user('a1000000-0000-0000-0000-0000000000b1');
  PERFORM public.jos_verify_production(v_run, true, 'OK');
  PERFORM pg_temp.as_user('a1000000-0000-0000-0000-0000000000c1');
  PERFORM public.jos_transfer_finished(v_run, 30);
  PERFORM pg_temp.check(pg_temp.fails(format('SELECT public.jos_transfer_finished(%L, 11)', v_run)), 'cannot transfer more than good output');
  PERFORM public.jos_transfer_finished(v_run, 10);
  PERFORM pg_temp.check(public.jos_balance(v_bottle, 'store') = 40 AND public.jos_balance(v_bottle, 'production') = 0, '40 packs in store');

  -- Sales: only available stock; client_ref makes a retry harmless.
  PERFORM pg_temp.as_user('a1000000-0000-0000-0000-0000000000d1');
  v_cust := public.jos_save_customer(f, NULL, 'Jos Distributor', 'distributor', '080', NULL, 0, 0);
  PERFORM pg_temp.check(pg_temp.fails(format('SELECT public.jos_create_sale(%L, %L, current_date, %L, NULL, 0, NULL, %L::jsonb)',
    f, 'c-over', v_cust, jsonb_build_array(jsonb_build_object('item_id', v_bottle, 'qty', 41, 'unit_price', 1500)))), 'cannot oversell');
  PERFORM pg_temp.check(NOT EXISTS (SELECT 1 FROM jos_sales WHERE client_ref = 'c-over'), 'failed sale left nothing');
  PERFORM pg_temp.check(pg_temp.fails(format('SELECT public.jos_create_sale(%L, %L, current_date, NULL, %L, 0, NULL, %L::jsonb, 100)',
    f, 'c-walk', 'Walk in', jsonb_build_array(jsonb_build_object('item_id', v_bottle, 'qty', 1, 'unit_price', 1500)))), 'walk-in must pay in full');
  v_sale := public.jos_create_sale(f, 'c-1', current_date, v_cust, NULL, 1000, NULL,
    jsonb_build_array(jsonb_build_object('item_id', v_bottle, 'qty', 20, 'unit_price', 1500)), 10000, 'cash', 'cash');
  v_sale2 := public.jos_create_sale(f, 'c-1', current_date, v_cust, NULL, 1000, NULL,
    jsonb_build_array(jsonb_build_object('item_id', v_bottle, 'qty', 20, 'unit_price', 1500)), 10000, 'cash', 'cash');
  PERFORM pg_temp.check(v_sale = v_sale2, 'same client_ref = same sale');
  PERFORM pg_temp.check(public.jos_balance(v_bottle, 'store') = 20, 'deducted once');
  PERFORM pg_temp.check((SELECT total FROM jos_sales WHERE id = v_sale) = 29000, 'total after discount');
  PERFORM pg_temp.check((SELECT count(*) FROM jos_payments WHERE sale_id = v_sale) = 1, 'one payment at sale');
  PERFORM pg_temp.check((SELECT balance FROM public.jos_customer_balances(f) WHERE customer_id = v_cust) = 19000, 'owes 19000');
  PERFORM public.jos_dispatch_sale(v_sale, current_date, 'Van 1', 'Musa', 'Jos North', NULL);
  PERFORM pg_temp.check(public.jos_balance(v_bottle, 'store') = 20, 'dispatch does not deduct');
  PERFORM pg_temp.check(pg_temp.fails(format('SELECT public.jos_dispatch_sale(%L, current_date, NULL, NULL, NULL, NULL)', v_sale)), 'no double dispatch');
  -- Return 2 packs: credit net of discount (1500 * 29000/30000 = 1450).
  v_line := (SELECT id FROM jos_sale_lines WHERE sale_id = v_sale);
  PERFORM public.jos_sales_return(v_sale, current_date, 'Damaged in transit', jsonb_build_array(jsonb_build_object('sale_line_id', v_line, 'qty', 2)));
  PERFORM pg_temp.check(public.jos_balance(v_bottle, 'store') = 22, 'return back in store');
  PERFORM pg_temp.check((SELECT balance FROM public.jos_customer_balances(f) WHERE customer_id = v_cust) = 16100, 'credit 2900');
  PERFORM pg_temp.check(pg_temp.fails(format('SELECT public.jos_sales_return(%L, current_date, %L, %L::jsonb)', v_sale, 'x',
    jsonb_build_array(jsonb_build_object('sale_line_id', v_line, 'qty', 19)))), 'cannot return more than sold');
  PERFORM pg_temp.check(pg_temp.fails(format('SELECT public.jos_record_payment(%L, current_date, NULL, %L, 16101, %L, %L, NULL, NULL)',
    f, v_sale, 'transfer', 'bank')), 'payment above owed refused');
  v_pay := public.jos_record_payment(f, current_date, NULL, v_sale, 6100, 'transfer', 'bank', 'TRX1', NULL);
  PERFORM public.jos_close_sales_day(f, current_date, 9900, NULL);
  PERFORM pg_temp.check((SELECT variance FROM jos_daily_closings WHERE factory_id = f) = -100, 'closing variance');
  PERFORM pg_temp.check(pg_temp.fails(format('SELECT public.jos_close_sales_day(%L, current_date, 0, NULL)', f)), 'close once');
  PERFORM pg_temp.check(pg_temp.fails(format('SELECT public.jos_verify_payment(%L)', v_pay)), 'sales cannot verify');

  -- Accounting verifies, records expenses, reconciles.
  PERFORM pg_temp.as_user('a1000000-0000-0000-0000-0000000000e1');
  PERFORM public.jos_verify_payment(v_pay);
  v_cat := (SELECT id FROM jos_expense_categories WHERE factory_id = f LIMIT 1);
  IF v_cat IS NULL THEN v_cat := public.jos_save_expense_category(f, NULL, 'Fuel'); END IF;
  PERFORM public.jos_record_expense(f, current_date, v_cat, 'Diesel', 'NNPC', 2000, 'cash');
  PERFORM public.jos_cash_entry(f, current_date, 'deposit', NULL, 5000, 'Banked');
  PERFORM pg_temp.check((SELECT SUM(amount) FROM jos_cash_book WHERE factory_id = f AND account = 'cash') = 3000, 'cash 10000-2000-5000');
  PERFORM pg_temp.check((SELECT SUM(amount) FROM jos_cash_book WHERE factory_id = f AND account = 'bank') = 11100, 'bank 6100+5000');
  PERFORM public.jos_reconcile(f, current_date, 'cash', 3000, NULL);
  PERFORM pg_temp.check((SELECT variance FROM jos_reconciliations WHERE factory_id = f AND account = 'cash') = 0, 'reconciled');
  PERFORM public.jos_reverse_payment(v_pay, 'Bounced');
  PERFORM pg_temp.check((SELECT SUM(amount) FROM jos_cash_book WHERE factory_id = f AND account = 'bank') = 5000, 'reversal in cash book');
  PERFORM pg_temp.check((SELECT balance FROM public.jos_customer_balances(f) WHERE customer_id = v_cust) = 16100, 'owed again');
  d := public.jos_dashboard(f);
  PERFORM pg_temp.check((d->>'finished_qty')::numeric = 22 AND (d->>'output_good')::numeric = 40 AND (d->>'sales_today')::numeric = 29000,
    'dashboard from real rows');

  -- Adjustments only by Admin.
  PERFORM pg_temp.as_user('a1000000-0000-0000-0000-0000000000b1');
  PERFORM public.jos_request_adjustment(f, current_date, v_cap, 'store', -10, 'Count short');
  PERFORM pg_temp.check(pg_temp.fails(format('SELECT public.jos_decide_adjustment(%L, true, NULL)',
    (SELECT id FROM jos_stock_adjustments WHERE factory_id = f))), 'store cannot approve its adjustment');
  PERFORM pg_temp.as_user('a1000000-0000-0000-0000-0000000000a1');
  PERFORM public.jos_decide_adjustment((SELECT id FROM jos_stock_adjustments WHERE factory_id = f), true, NULL);
  PERFORM pg_temp.check(public.jos_balance(v_cap, 'store') = 390, 'adjusted 400-10');
  PERFORM pg_temp.check((SELECT count(*) FROM audit_logs WHERE factory_id = f AND new_value ? 'ref') >= 15, 'postings audited');
END $$;

-- @@ Test 3: RLS -- direct reads are factory- and department-scoped; no direct writes
DO $$
DECLARE n int;
BEGIN
  SET LOCAL ROLE authenticated;
  PERFORM set_config('test.uid', 'a1000000-0000-0000-0000-0000000000f1', true);
  n := (SELECT count(*) FROM jos_sales); IF n <> 0 THEN RAISE EXCEPTION 'kubwa staff saw % jos sales', n; END IF;
  n := (SELECT count(*) FROM jos_items); IF n <> 0 THEN RAISE EXCEPTION 'kubwa staff saw jos items'; END IF;
  PERFORM set_config('test.uid', 'a1000000-0000-0000-0000-0000000000b1', true);
  n := (SELECT count(*) FROM jos_items); IF n = 0 THEN RAISE EXCEPTION 'store sees items'; END IF;
  n := (SELECT count(*) FROM jos_sales); IF n <> 0 THEN RAISE EXCEPTION 'store saw sales'; END IF;
  n := (SELECT count(*) FROM jos_cash_book); IF n <> 0 THEN RAISE EXCEPTION 'store saw cash book'; END IF;
  PERFORM set_config('test.uid', 'a1000000-0000-0000-0000-0000000000e1', true);
  n := (SELECT count(*) FROM jos_cash_book); IF n = 0 THEN RAISE EXCEPTION 'accounting sees cash book'; END IF;
  BEGIN
    UPDATE jos_payments SET amount = 1;
    RAISE EXCEPTION 'direct update allowed';
  EXCEPTION WHEN insufficient_privilege THEN NULL;
  END;
  BEGIN
    DELETE FROM jos_stock_movements;
    RAISE EXCEPTION 'direct delete allowed';
  EXCEPTION WHEN insufficient_privilege THEN NULL;
  END;
  RESET ROLE;
END $$;
