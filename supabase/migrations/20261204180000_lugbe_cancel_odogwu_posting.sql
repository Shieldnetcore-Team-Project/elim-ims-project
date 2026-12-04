-- ============================================================================
-- Lugbe: cancel Odogwu's posting INV20261204-41830, goods back to the
-- Warehouse, and take Odogwu's account off
-- ----------------------------------------------------------------------------
-- User (2026-12-04): "please clear off this transaction and return the goods
-- to warehouse in lugbe, delete the account:
--   12/4/2026 Posted to Distributor INV20261204-41830 Odogwu
--   75cl Bottled Water × 500 Prudence posted".
-- 1. The posting: cancelled exactly as the Warehouse's own Cancel posting
--    does for a distributor posting (cancel_warehouse_posting 'sale' ->
--    _reverse_posted_sale): the 500 go back into Lugbe's Warehouse stock
--    (an inventory 'returned' movement on the invoice number), the debt it
--    made is removed, anything paid on it goes to the customer's credit, a
--    REVERSAL row is posted on the customer ledger, and the invoice is
--    soft-deleted -- it no longer counts anywhere.
-- 2. The account: Odogwu is taken off every customer / distributor list and
--    picker (removed_at set, registered cleared, as remove_customer does).
--    It can't be deleted outright: the customer ledger is append-only history
--    and still points at it. Kept, with a notice, if it has any other live
--    invoice or still owes / holds money (then nothing about the account
--    changes -- the posting is still cancelled).
-- Only acts on that invoice, in Lugbe, while it is a live posted sale to a
-- customer named Odogwu; otherwise a notice says why and nothing changes.
-- Audit-logged. Safe to run again.
-- ============================================================================

DO $$
DECLARE
  v_f uuid := (SELECT id FROM factories WHERE code = 'lugbe');
  v_inv constant text := 'INV20261204-41830';
  v_s sales%ROWTYPE;
  v_c customers%ROWTYPE;
  v_lines jsonb;
  v_why text;
BEGIN
  IF v_f IS NULL THEN RAISE NOTICE 'Skipped: no Lugbe factory'; RETURN; END IF;

  SELECT * INTO v_s FROM sales WHERE factory_id = v_f AND invoice_number = v_inv FOR UPDATE;
  IF NOT FOUND THEN
    RAISE NOTICE 'Skipped: no Lugbe invoice %', v_inv;
    RETURN;
  END IF;
  SELECT * INTO v_c FROM customers WHERE id = v_s.customer_id;

  IF v_s.deleted_at IS NOT NULL THEN
    RAISE NOTICE '% was already cancelled', v_inv;
  ELSIF COALESCE(v_c.name, v_s.customer_name, '') !~* 'odogwu' THEN
    RAISE NOTICE 'Skipped: % is to "%", not Odogwu -- nothing changed', v_inv, COALESCE(v_c.name, v_s.customer_name);
    RETURN;
  ELSIF v_s.status <> 'posted' THEN
    RAISE NOTICE 'Skipped: % is %, not posted -- nothing changed', v_inv, v_s.status;
    RETURN;
  ELSE
    v_lines := (SELECT jsonb_agg(jsonb_build_object('product', p.name, 'quantity', i.quantity, 'unit_price', i.unit_price))
                  FROM sale_items i JOIN products p ON p.id = i.product_id WHERE i.sale_id = v_s.id);
    INSERT INTO audit_logs(user_id, factory_id, action, entity, entity_id, old_value, new_value)
    VALUES (auth.uid(), v_f, 'cancel_warehouse_posting', 'sales', v_s.id::text,
            jsonb_build_object('invoice', v_inv, 'customer', v_c.name, 'grand_total', v_s.grand_total,
                               'sale_date', v_s.sale_date, 'lines', v_lines),
            jsonb_build_object('reason', 'Cleared off on request; goods back to the Warehouse (user, 2026-12-04)'));
    PERFORM public._reverse_posted_sale(v_s.id, 'Cancelled: cleared off on request (2026-12-04)');
    RAISE NOTICE '% cancelled: % back in Lugbe Warehouse stock', v_inv, v_lines;
  END IF;

  -- The account.
  IF v_c.id IS NULL THEN RETURN; END IF;
  SELECT * INTO v_c FROM customers WHERE id = v_c.id FOR UPDATE;
  IF v_c.removed_at IS NOT NULL THEN
    RAISE NOTICE '% was already taken off', v_c.name;
    RETURN;
  END IF;
  v_why := CASE
    WHEN EXISTS (SELECT 1 FROM sales WHERE customer_id = v_c.id AND deleted_at IS NULL AND status::text NOT IN ('cancelled', 'rejected'))
      THEN 'has other invoices'
    WHEN COALESCE(v_c.outstanding_balance, 0) > 0 THEN format('owes %s', v_c.outstanding_balance)
    WHEN COALESCE(v_c.credit_balance, 0) > 0 THEN format('holds %s paid in advance (refund it first)', v_c.credit_balance)
  END;
  IF v_why IS NOT NULL THEN
    RAISE NOTICE '% kept: it %', v_c.name, v_why;
    RETURN;
  END IF;
  UPDATE customers
     SET removed_at = now(), removed_by = auth.uid(),
         removed_reason = 'Account deleted on request after ' || v_inv || ' was cancelled (2026-12-04)',
         registered = false, updated_at = now()
   WHERE id = v_c.id;
  INSERT INTO audit_logs(user_id, factory_id, action, entity, entity_id, old_value, new_value)
  VALUES (auth.uid(), v_f, 'remove_customer', 'customers', v_c.id::text,
          jsonb_build_object('name', v_c.name, 'registered', v_c.registered),
          jsonb_build_object('reason', 'Account deleted on request (user, 2026-12-04)'));
  RAISE NOTICE '% taken off every customer and distributor list', v_c.name;
END $$;

NOTIFY pgrst, 'reload schema';
