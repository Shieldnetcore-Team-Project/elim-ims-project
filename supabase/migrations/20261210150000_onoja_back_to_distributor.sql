-- ============================================================================
-- Kubwa: ONOJA JOHNSON is a distributor, not a marketer
-- ----------------------------------------------------------------------------
-- User (2026-12-10): "ONOJA is a distributor in Kubwa factory, please return
-- him and everything about him to a distributor and not to be seen in the
-- marketers list" -- he was showing in Warehouse › Post › Marketers as
-- "ONOJA JOHNSON · SR-09" (added there with "+ New marketer").
--
-- For the Kubwa marketer whose name contains ONOJA:
--   1. Postings made to him as a marketer are reversed back into Warehouse
--      stock (as reverse_stock_dispatch does), so the Warehouse can post the
--      goods again under Post › Distributors. A posting he has already sold
--      or returned part of is left alone and listed.
--   2. If his distributor record had been moved onto the marketer, that is
--      undone: invoices, debts and payments go back on the distributor
--      account (no marketer), jugs held go back to the distributor.
--   3. The distributor record is a distributor again: no marketer, registered,
--      not removed -- on Post › Distributors and the Distributor lists.
--   4. The marketer is deleted if nothing is recorded on him; otherwise set
--      inactive (off every marketer list and dropdown), keeping the reversed
--      postings as a record, and what is kept is listed.
-- Kubwa only. Audit-logged. Safe to run again. Ends with a result table.
-- Paste into the Supabase SQL Editor.
-- ============================================================================

CREATE TEMP TABLE IF NOT EXISTS _onoja_report(n serial, what text, detail text) ON COMMIT PRESERVE ROWS;
TRUNCATE _onoja_report;

DO $$
DECLARE
  v_f uuid := (SELECT id FROM factories WHERE code = 'water');
  v_rep sales_reps%ROWTYPE;
  v_nrep int;
  v_cust uuid; v_ncust int; v_cname text;
  v_d stock_dispatches%ROWTYPE;
  v_item record;
  v_before numeric;
  v_ok boolean;
  v_reversed int := 0;
  v_n int;
  v_row record;
  v_hist jsonb;
  v_has_mfa boolean := to_regclass('public.marketer_former_accounts') IS NOT NULL;
  v_moved boolean := false;
  v_note constant text := 'ONOJA JOHNSON is a distributor, not a marketer (Kubwa, 2026-12-10)';
BEGIN
  IF v_f IS NULL THEN
    INSERT INTO _onoja_report(what, detail) VALUES ('Skipped', 'No Kubwa factory');
    RETURN;
  END IF;

  SELECT count(*) INTO v_nrep FROM sales_reps
   WHERE factory_id = v_f AND kind = 'rep' AND full_name ~* '\monoja\M';
  IF v_nrep > 1 THEN
    INSERT INTO _onoja_report(what, detail)
    SELECT 'Skipped -- more than one ONOJA marketer', string_agg(full_name || COALESCE(' · ' || code, '') || ' (' || status || ')', '; ')
      FROM sales_reps WHERE factory_id = v_f AND kind = 'rep' AND full_name ~* '\monoja\M';
    RETURN;
  END IF;
  SELECT * INTO v_rep FROM sales_reps WHERE factory_id = v_f AND kind = 'rep' AND full_name ~* '\monoja\M';

  -- The distributor record: not another marketer's customer.
  SELECT count(*), min(c.id::text)::uuid INTO v_ncust, v_cust FROM customers c
   WHERE c.factory_id = v_f AND c.name ~* '\monoja\M'
     AND (c.sales_rep_id IS NULL OR c.sales_rep_id = v_rep.id);
  IF v_ncust > 1 THEN
    INSERT INTO _onoja_report(what, detail)
    SELECT 'Skipped -- more than one ONOJA customer record', string_agg(name || COALESCE(' / ' || code, ''), '; ')
      FROM customers c WHERE c.factory_id = v_f AND c.name ~* '\monoja\M'
       AND (c.sales_rep_id IS NULL OR c.sales_rep_id = v_rep.id);
    RETURN;
  END IF;
  SELECT name INTO v_cname FROM customers WHERE id = v_cust;
  INSERT INTO _onoja_report(what, detail) VALUES
    ('Marketer found', COALESCE(v_rep.full_name || COALESCE(' · ' || v_rep.code, '') || ' (' || v_rep.status || ')', 'none -- already gone')),
    ('Distributor record', COALESCE(v_cname, 'none found in Kubwa'));

  IF v_rep.id IS NOT NULL THEN
    -- 1. Postings to him as a marketer -> back into Warehouse stock.
    FOR v_d IN SELECT * FROM stock_dispatches WHERE sales_rep_id = v_rep.id AND status = 'posted'
                ORDER BY dispatch_date, created_at FOR UPDATE LOOP
      v_ok := true;
      FOR v_item IN SELECT * FROM stock_dispatch_items WHERE dispatch_id = v_d.id LOOP
        IF COALESCE((SELECT quantity FROM rep_stock WHERE sales_rep_id = v_rep.id AND product_id = v_item.product_id), 0) < v_item.quantity THEN
          v_ok := false;
        END IF;
      END LOOP;
      IF NOT v_ok THEN
        INSERT INTO _onoja_report(what, detail)
        VALUES ('Posting NOT reversed (part already sold/returned)', v_d.dispatch_number || ' of ' || v_d.dispatch_date);
        CONTINUE;
      END IF;
      FOR v_item IN SELECT i.*, p.name AS pname FROM stock_dispatch_items i JOIN products p ON p.id = i.product_id
                     WHERE i.dispatch_id = v_d.id LOOP
        SELECT quantity INTO v_before FROM rep_stock
         WHERE sales_rep_id = v_rep.id AND product_id = v_item.product_id FOR UPDATE;
        UPDATE rep_stock SET quantity = quantity - v_item.quantity, updated_at = now()
         WHERE sales_rep_id = v_rep.id AND product_id = v_item.product_id;
        INSERT INTO rep_stock_movements(factory_id, sales_rep_id, product_id, movement_type, quantity, reference, reason, user_id, quantity_before, quantity_after)
        VALUES (v_d.factory_id, v_rep.id, v_item.product_id, 'reversal', -v_item.quantity, v_d.dispatch_number,
                v_note, auth.uid(), v_before, v_before - v_item.quantity);
        SELECT current_stock INTO v_before FROM products WHERE id = v_item.product_id FOR UPDATE;
        UPDATE products SET current_stock = current_stock + v_item.quantity, updated_at = now() WHERE id = v_item.product_id;
        INSERT INTO inventory_movements(factory_id, product_id, movement_type, quantity, reference, reason, user_id, quantity_before, quantity_after)
        VALUES (v_d.factory_id, v_item.product_id, 'return_from_rep', v_item.quantity, v_d.dispatch_number,
                'Posting reversed: ' || v_note, auth.uid(), v_before, v_before + v_item.quantity);
        INSERT INTO _onoja_report(what, detail)
        VALUES ('Posting reversed -- post again to the distributor',
                v_d.dispatch_number || ' of ' || v_d.dispatch_date || ': ' || v_item.pname || ' x ' || v_item.quantity);
      END LOOP;
      -- jugs posted with it are undone by trg_containers_dispatch_status
      UPDATE stock_dispatches SET status = 'reversed', reversed_by = auth.uid(), reversed_at = now(), reverse_reason = v_note
       WHERE id = v_d.id;
      v_reversed := v_reversed + 1;
    END LOOP;
  END IF;

  IF v_cust IS NOT NULL THEN
    -- 2. History of the distributor account back off the marketer.
    --    (marketer_former_accounts only exists once 20261204210000 has run)
    IF v_has_mfa THEN
      EXECUTE 'SELECT EXISTS (SELECT 1 FROM public.marketer_former_accounts WHERE customer_id = $1)'
         INTO v_moved USING v_cust;
    END IF;
    ALTER TABLE public.sales DISABLE TRIGGER trg_sales_stamp_account_rep;
    UPDATE sales SET account_rep_id = NULL
     WHERE customer_id = v_cust AND sales_rep_id IS NULL AND account_rep_id IS NOT NULL
       AND (account_rep_id = v_rep.id
            OR v_moved);
    GET DIAGNOSTICS v_n = ROW_COUNT;
    ALTER TABLE public.sales ENABLE TRIGGER trg_sales_stamp_account_rep;
    IF v_n > 0 THEN INSERT INTO _onoja_report(what, detail) VALUES ('Invoices back on the distributor account', v_n::text); END IF;

    ALTER TABLE public.debts DISABLE TRIGGER trg_debts_stamp_account_rep;
    UPDATE debts SET account_rep_id = NULL
     WHERE (customer_id = v_cust OR sale_id IN (SELECT id FROM sales WHERE customer_id = v_cust AND sales_rep_id IS NULL))
       AND sales_rep_id IS NULL AND account_rep_id IS NOT NULL
       AND (account_rep_id = v_rep.id
            OR v_moved);
    GET DIAGNOSTICS v_n = ROW_COUNT;
    ALTER TABLE public.debts ENABLE TRIGGER trg_debts_stamp_account_rep;
    IF v_n > 0 THEN INSERT INTO _onoja_report(what, detail) VALUES ('Debts back on the distributor account', v_n::text); END IF;

    ALTER TABLE public.payments_received DISABLE TRIGGER trg_payments_stamp_account_rep;
    UPDATE payments_received
       SET account_rep_id = NULL,
           collected_by_rep = CASE WHEN collected_by_rep = v_rep.id THEN NULL ELSE collected_by_rep END
     WHERE (customer_id = v_cust OR sale_id IN (SELECT id FROM sales WHERE customer_id = v_cust AND sales_rep_id IS NULL))
       AND account_rep_id IS NOT NULL
       AND (account_rep_id = v_rep.id
            OR v_moved);
    GET DIAGNOSTICS v_n = ROW_COUNT;
    ALTER TABLE public.payments_received ENABLE TRIGGER trg_payments_stamp_account_rep;
    IF v_n > 0 THEN INSERT INTO _onoja_report(what, detail) VALUES ('Payments back on the distributor account', v_n::text); END IF;

    IF v_has_mfa THEN
      EXECUTE 'DELETE FROM public.marketer_former_accounts WHERE customer_id = $1' USING v_cust;
    END IF;

    -- Jugs still with the marketer go to the distributor.
    IF v_rep.id IS NOT NULL THEN
      FOR v_row IN SELECT container_type_id, balance FROM container_balances
                    WHERE holder_type = 'sales_rep' AND holder_id = v_rep.id AND balance > 0 LOOP
        INSERT INTO container_movements(factory_id, container_type_id, from_type, from_id, to_type, to_id,
                                        quantity, source, reference, notes, created_by)
        VALUES (v_f, v_row.container_type_id, 'sales_rep', v_rep.id, 'customer', v_cust,
                v_row.balance, 'merge', v_rep.code, v_note, auth.uid());
        INSERT INTO _onoja_report(what, detail) VALUES ('Jugs moved to the distributor', v_row.balance::text);
      END LOOP;
    END IF;

    -- 3. A distributor again.
    PERFORM set_config('elim.reassign_reason', v_note, true);
    UPDATE customers
       SET sales_rep_id = CASE WHEN sales_rep_id = v_rep.id THEN NULL ELSE sales_rep_id END,
           registered = true, removed_at = NULL, removed_by = NULL, removed_reason = NULL, updated_at = now()
     WHERE id = v_cust
       AND (sales_rep_id IS NOT NULL OR NOT registered OR removed_at IS NOT NULL);
    GET DIAGNOSTICS v_n = ROW_COUNT;
    PERFORM set_config('elim.reassign_reason', '', true);
    INSERT INTO _onoja_report(what, detail)
    VALUES ('Distributor record', CASE WHEN v_n > 0 THEN 'restored as a distributor' ELSE 'already a distributor' END);
  END IF;

  -- 4. The marketer.
  IF v_rep.id IS NOT NULL THEN
    v_hist := public._marketer_history(v_rep.id);
    v_ok := false;
    IF v_hist = '{}'::jsonb THEN
      -- nothing recorded on him: delete him outright
      BEGIN
        DELETE FROM rep_stock WHERE sales_rep_id = v_rep.id;
        DELETE FROM sales_reps WHERE id = v_rep.id;
        v_ok := true;
      EXCEPTION WHEN foreign_key_violation THEN
        v_ok := false;
      END;
    END IF;
    IF v_ok THEN
      INSERT INTO _onoja_report(what, detail)
      VALUES ('Marketer', v_rep.full_name || COALESCE(' · ' || v_rep.code, '') || ' deleted -- off every marketer list');
    ELSE
      -- reversed postings stay on him as a record; inactive = off every list
      UPDATE sales_reps SET status = 'inactive' WHERE id = v_rep.id;
      INSERT INTO _onoja_report(what, detail)
      VALUES ('Marketer', v_rep.full_name || COALESCE(' · ' || v_rep.code, '') || ' set inactive -- off every marketer list'),
             ('Kept on the inactive marketer (records only)',
              COALESCE((SELECT string_agg(key || ' ' || value, ', ') FROM jsonb_each_text(v_hist)), '-'));
    END IF;

    INSERT INTO audit_logs(user_id, factory_id, action, entity, entity_id, old_value, new_value)
    VALUES (auth.uid(), v_f, 'marketer_back_to_distributor', 'sales_reps', v_rep.id::text, to_jsonb(v_rep),
            jsonb_build_object('customer_id', v_cust, 'customer', v_cname, 'postings_reversed', v_reversed,
                               'history', v_hist, 'reason', v_note));
  END IF;
END $$;

NOTIFY pgrst, 'reload schema';

SELECT n AS "#", what AS "Item", detail AS "Result" FROM _onoja_report ORDER BY n;
