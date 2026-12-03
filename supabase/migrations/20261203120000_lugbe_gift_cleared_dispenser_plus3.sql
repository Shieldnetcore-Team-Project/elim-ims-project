-- ============================================================================
-- Lugbe Warehouse: one gift cleared, Dispenser Water 23 -> 26 (3 Dec 2026)
-- ----------------------------------------------------------------------------
-- User (2026-12-03), Lugbe only:
--   1. "return and clear this posting in the warehouse:
--       02/12/2026 19:03:07  Chairman's gift  CGF-20261202-64990
--       Chairman's gift -- Marketers  Sachet Water x 6  posted"
--      The gift is removed as if never posted: its products go back into
--      Warehouse stock, its stock-out rows and the gift itself are deleted,
--      so it leaves Recent activity, the Activity Log and Accounts. The
--      whole gift is kept in the audit log.
--   2. "add 3 dispenser water to the warehouse to make 26 instead of 23":
--      Lugbe's Dispenser Water goes up by 3 (an "adjusted" Warehouse
--      movement), only while it stands at 23.
-- Kubwa is not read or changed. Safe to run again: a cleared gift is gone,
-- and Dispenser Water at 26 is left alone.
-- ============================================================================

DO $$
DECLARE
  v_f uuid := (SELECT id FROM factories WHERE code = 'lugbe');
  v_gift chairmans_gifts%ROWTYPE;
  v_items jsonb;
  i record;
  v_prod products%ROWTYPE;
  v_n int;
BEGIN
  IF v_f IS NULL THEN
    RAISE EXCEPTION 'Lugbe Factory not found -- nothing changed';
  END IF;

  -- 1. The gift.
  SELECT * INTO v_gift FROM chairmans_gifts WHERE gift_number = 'CGF-20261202-64990' AND factory_id = v_f;
  IF NOT FOUND THEN
    RAISE NOTICE 'Gift CGF-20261202-64990 is not in Lugbe (already cleared?) -- nothing changed';
  ELSE
    SELECT jsonb_agg(jsonb_build_object('product_id', gi.product_id, 'product', p.name, 'quantity', gi.quantity,
                                        'unit_cost', gi.unit_cost, 'line_value', gi.line_value))
      INTO v_items
      FROM chairmans_gift_items gi JOIN products p ON p.id = gi.product_id
     WHERE gi.gift_id = v_gift.id;

    FOR i IN SELECT product_id, sum(quantity) AS qty FROM chairmans_gift_items
              WHERE gift_id = v_gift.id GROUP BY product_id LOOP
      UPDATE products SET current_stock = current_stock + i.qty, updated_at = now() WHERE id = i.product_id;
      RAISE NOTICE 'RETURNED % x % to the Lugbe Warehouse',
        (SELECT name FROM products WHERE id = i.product_id), i.qty;
    END LOOP;

    DELETE FROM inventory_movements
     WHERE factory_id = v_f AND reference = v_gift.gift_number AND movement_type = 'issued';
    DELETE FROM chairmans_gift_items WHERE gift_id = v_gift.id;
    DELETE FROM chairmans_gifts WHERE id = v_gift.id;

    INSERT INTO audit_logs (user_id, factory_id, action, entity, entity_id, old_value, new_value)
    VALUES (auth.uid(), v_f, 'delete', 'chairmans_gift', v_gift.id::text,
            to_jsonb(v_gift) || jsonb_build_object('items', v_items),
            jsonb_build_object('reason', 'Cleared at the user''s request (3 Dec 2026); products back in Warehouse stock'));
    RAISE NOTICE 'Gift % cleared', v_gift.gift_number;
  END IF;

  -- 2. Dispenser Water +3.
  v_n := (SELECT count(*) FROM products WHERE factory_id = v_f AND lower(btrim(name)) = 'dispenser water');
  IF v_n <> 1 THEN
    RAISE NOTICE 'SKIPPED Dispenser Water -- Lugbe has % products with that name; add the 3 on the Warehouse page', v_n;
    RETURN;
  END IF;
  SELECT * INTO v_prod FROM products WHERE factory_id = v_f AND lower(btrim(name)) = 'dispenser water' FOR UPDATE;
  IF v_prod.current_stock = 26 THEN
    RAISE NOTICE 'Dispenser Water already at 26 -- nothing changed';
  ELSIF v_prod.current_stock <> 23 THEN
    RAISE NOTICE 'SKIPPED Dispenser Water -- stock is %, not 23; add the difference on the Warehouse page', v_prod.current_stock;
  ELSE
    UPDATE products SET current_stock = 26, updated_at = now() WHERE id = v_prod.id;
    INSERT INTO inventory_movements (factory_id, product_id, movement_type, quantity, reference, reason, user_id,
                                     quantity_before, quantity_after)
    VALUES (v_f, v_prod.id, 'adjusted', 3, 'LUG-DISP-ADJ-2026-12-03',
            'Warehouse count: 3 Dispenser Water added (23 -> 26), user 3 Dec 2026', auth.uid(), 23, 26);
    INSERT INTO audit_logs (user_id, factory_id, action, entity, entity_id, old_value, new_value)
    VALUES (auth.uid(), v_f, 'stock_adjustment', 'products', v_prod.id::text,
            jsonb_build_object('current_stock', 23), jsonb_build_object('current_stock', 26, 'added', 3));
    RAISE NOTICE 'Dispenser Water 23 -> 26';
  END IF;
END $$;
