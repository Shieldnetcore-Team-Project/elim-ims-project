-- ============================================================================
-- Lugbe Retail Shop: sale INV20261203-57549, 50cl Bottled Water 100 -> 152
-- (3 Dec 2026)
-- ----------------------------------------------------------------------------
-- User (2026-12-03), on Retail › All activity in Lugbe (walk-in sale of
-- 3 Dec, 12:05:20, paid 921,150 by POS): "adjust the figure for 50cl 152
-- packs instead of 100 in lugbe retail shop and account/finance".
-- The 50cl Bottled Water line goes from 100 to 152 packs at the line's own
-- price per pack, and everything that follows the sale moves with it:
--   sale_items   quantity 152, line total (and any per-pack discount /
--                surcharge) for 152
--   sales        subtotal, grand total and amount paid up by 52 packs
--                (walk-in, paid in full: balance stays 0)
--   payments     the point-of-sale payment up by the same amount, so the
--                shop's takings and Account/Finance agree
--   shop stock   52 more packs of 50cl off the Retail Shop (rep_stock, with
--                a 'sold' movement on the invoice)
-- Audit-logged. Lugbe only. Safe to run again (skips once the line is 152).
-- ============================================================================

DO $$
DECLARE
  v_f uuid := (SELECT id FROM factories WHERE code = 'lugbe');
  v_sale sales%ROWTYPE;
  v_item sale_items%ROWTYPE;
  v_n int;
  v_new_qty constant numeric := 152;
  v_delta numeric;
  v_per_pack numeric;      -- what the customer pays per pack on this line
  v_add numeric;
  v_pay payments_received%ROWTYPE;
  v_before numeric;
  v_day_status text;
BEGIN
  IF v_f IS NULL THEN RAISE EXCEPTION 'Lugbe Factory not found -- nothing changed'; END IF;

  SELECT * INTO v_sale FROM sales
   WHERE factory_id = v_f AND invoice_number = 'INV20261203-57549' AND deleted_at IS NULL FOR UPDATE;
  IF NOT FOUND THEN
    RAISE NOTICE 'SKIPPED -- sale INV20261203-57549 not found in Lugbe; nothing changed';
    RETURN;
  END IF;

  SELECT count(*) INTO v_n FROM sale_items si JOIN products p ON p.id = si.product_id
   WHERE si.sale_id = v_sale.id AND lower(regexp_replace(p.name, '[^a-zA-Z0-9]', '', 'g')) = '50clbottledwater';
  IF v_n <> 1 THEN
    RAISE NOTICE 'SKIPPED -- the sale has % lines of 50cl Bottled Water (expected 1); nothing changed', v_n;
    RETURN;
  END IF;
  SELECT si.* INTO v_item FROM sale_items si JOIN products p ON p.id = si.product_id
   WHERE si.sale_id = v_sale.id AND lower(regexp_replace(p.name, '[^a-zA-Z0-9]', '', 'g')) = '50clbottledwater'
   FOR UPDATE OF si;

  IF v_item.quantity = v_new_qty THEN
    RAISE NOTICE '50cl Bottled Water is already 152 packs on INV20261203-57549 -- nothing changed';
    RETURN;
  ELSIF v_item.quantity <> 100 THEN
    RAISE NOTICE 'SKIPPED -- 50cl Bottled Water on INV20261203-57549 is % packs, not 100; nothing changed', v_item.quantity;
    RETURN;
  END IF;

  v_delta := v_new_qty - v_item.quantity;                         -- 52
  v_per_pack := round(v_item.line_total / v_item.quantity, 2);
  v_add := round(v_per_pack * v_delta, 2);

  -- The shop must hold the 52 packs.
  IF v_sale.sales_rep_id IS NOT NULL THEN
    SELECT quantity INTO v_before FROM rep_stock
     WHERE sales_rep_id = v_sale.sales_rep_id AND product_id = v_item.product_id FOR UPDATE;
    IF COALESCE(v_before, 0) < v_delta THEN
      RAISE NOTICE 'SKIPPED -- the Retail Shop holds % packs of 50cl, fewer than the 52 more sold; nothing changed', COALESCE(v_before, 0);
      RETURN;
    END IF;
  END IF;

  -- Point-of-sale payment for this sale (one; the latest if several).
  SELECT * INTO v_pay FROM payments_received
   WHERE sale_id = v_sale.id AND status::text NOT IN ('reversed', 'rejected')
   ORDER BY created_at DESC LIMIT 1 FOR UPDATE;

  -- 1. The line.
  UPDATE sale_items SET
    quantity   = v_new_qty,
    line_total = line_total + v_add,
    discount   = round(COALESCE(unit_discount, 0) * v_new_qty, 2),
    surcharge  = round(COALESCE(unit_surcharge, 0) * v_new_qty, 2)
   WHERE id = v_item.id;

  -- 2. The invoice: paid in full stays paid in full.
  UPDATE sales SET
    subtotal    = subtotal + round(v_item.unit_price * v_delta, 2),
    grand_total = grand_total + v_add,
    amount_paid = amount_paid + CASE WHEN COALESCE(v_sale.balance, 0) = 0 THEN v_add ELSE 0 END,
    balance     = CASE WHEN COALESCE(v_sale.balance, 0) = 0 THEN 0 ELSE balance + v_add END
   WHERE id = v_sale.id;

  -- 3. The payment.
  IF COALESCE(v_sale.balance, 0) = 0 AND v_pay.id IS NOT NULL THEN
    UPDATE payments_received SET amount = amount + v_add WHERE id = v_pay.id;
  ELSIF COALESCE(v_sale.balance, 0) = 0 THEN
    RAISE NOTICE 'No payment row found for the sale -- only the invoice was changed';
  ELSE
    -- A sale with a balance: the extra is owed on its debt.
    UPDATE debts SET total_amount = total_amount + v_add, outstanding = outstanding + v_add,
           status = CASE WHEN status = 'paid' THEN 'partial' ELSE status END, updated_at = now()
     WHERE sale_id = v_sale.id;
  END IF;

  -- 4. The shop's stock.
  IF v_sale.sales_rep_id IS NOT NULL THEN
    UPDATE rep_stock SET quantity = quantity - v_delta, updated_at = now()
     WHERE sales_rep_id = v_sale.sales_rep_id AND product_id = v_item.product_id;
    INSERT INTO rep_stock_movements(factory_id, sales_rep_id, product_id, movement_type, quantity, reference, reason,
                                    user_id, quantity_before, quantity_after)
    VALUES (v_f, v_sale.sales_rep_id, v_item.product_id, 'sold', -v_delta, v_sale.invoice_number,
            'Correction: 50cl Bottled Water 100 -> 152 packs on this sale (user, 3 Dec 2026)', auth.uid(),
            v_before, v_before - v_delta);
  END IF;

  INSERT INTO audit_logs(user_id, factory_id, action, entity, entity_id, old_value, new_value)
  VALUES (auth.uid(), v_f, 'correct_sale_quantity', 'sales', v_sale.id::text,
          jsonb_build_object('invoice', v_sale.invoice_number, 'product', '50cl Bottled Water', 'quantity', 100,
                             'grand_total', v_sale.grand_total, 'amount_paid', v_sale.amount_paid,
                             'payment', CASE WHEN v_pay.id IS NULL THEN NULL ELSE jsonb_build_object('id', v_pay.id, 'amount', v_pay.amount) END),
          jsonb_build_object('quantity', v_new_qty, 'added', v_add, 'per_pack', v_per_pack,
                             'grand_total', v_sale.grand_total + v_add,
                             'reason', 'User 3 Dec 2026: 50cl was 152 packs, not 100'));

  SELECT r.status INTO v_day_status FROM outlet_day_reconciliations r
   WHERE r.sales_rep_id = v_sale.sales_rep_id AND r.close_date = v_sale.sale_date;
  IF v_day_status IS NOT NULL THEN
    RAISE NOTICE 'Note: the shop''s cash-up for % is already % -- its saved figures show the old total', v_sale.sale_date, v_day_status;
  END IF;

  RAISE NOTICE 'INV20261203-57549: 50cl 100 -> 152 packs (+% at % a pack); total % -> %',
    v_add, v_per_pack, v_sale.grand_total, v_sale.grand_total + v_add;
END $$;
