-- ============================================================================
-- Lugbe Warehouse: opening stock for Bottle Water (1 Dec 2026)
-- ----------------------------------------------------------------------------
-- User (2026-12-01): "update lugbe warehouse with this stocks as an opening
-- stock for just bottles":
--   75cl Bottle Water   36,890 packs
--   50cl Bottle Water      487 packs
--   35cl Bottle Water    3,487 packs
-- Done the way Kubwa's 30 Oct balance brought forward was (20261030120000):
-- the product's Warehouse stock becomes the figure, and the difference is one
-- 'opening_balance' line in the Warehouse ledger (inventory_movements),
-- reference LUGBE-WH-OPENING-2026-12-01. The line is dated 30 Nov 23:59:59
-- (Lagos), so today's Warehouse Products Report shows it as Opening; today's
-- releases, postings and sales then move it as normal.
-- Lugbe only (user: "any adjustment we do in Lugbe, let it be for just Lugbe,
-- as Kubwa is stable"): only Lugbe's finished Bottle Water products are read
-- or written. Sachet, dispenser and every other product are not touched.
-- A product not found, or matched more than once, is left alone with a
-- notice. Posted once: running this again never resets stock that has moved
-- since. One audit row lists every change. Values are read with := (no
-- select-into) for the Supabase SQL Editor.
-- ============================================================================

DO $$
DECLARE
  v_factory uuid := (SELECT id FROM factories WHERE code = 'lugbe');
  v_ref constant text := 'LUGBE-WH-OPENING-2026-12-01';
  v_at constant timestamptz := '2026-11-30 23:59:59+01';
  v_count record;
  v_n int;
  v_pid uuid;
  v_name text;
  v_unit text;
  v_before numeric;
  v_delta numeric;
  v_done jsonb := '[]'::jsonb;
BEGIN
  IF v_factory IS NULL THEN
    RAISE NOTICE 'No Lugbe Factory -- nothing changed';
    RETURN;
  END IF;

  FOR v_count IN SELECT * FROM (VALUES
      ('75cl Bottle Water', '^75 ?cl bottle', 36890::numeric),
      ('50cl Bottle Water', '^50 ?cl bottle',   487),
      ('35cl Bottle Water', '^35 ?cl bottle',  3487)) AS t(label, pattern, counted)
  LOOP
    v_n := (SELECT count(*) FROM products
             WHERE factory_id = v_factory AND product_type = 'finished' AND active
               AND btrim(name) ~* v_count.pattern);
    IF v_n <> 1 THEN
      RAISE NOTICE 'Lugbe %: % matching products -- not changed', v_count.label, v_n;
      CONTINUE;
    END IF;
    v_pid := (SELECT id FROM products
               WHERE factory_id = v_factory AND product_type = 'finished' AND active
                 AND btrim(name) ~* v_count.pattern);
    PERFORM 1 FROM products WHERE id = v_pid FOR UPDATE;
    v_name := (SELECT name FROM products WHERE id = v_pid);
    v_unit := (SELECT unit FROM products WHERE id = v_pid);

    -- Posted once; afterwards the stock moves with the Warehouse's work.
    IF EXISTS (SELECT 1 FROM inventory_movements WHERE product_id = v_pid AND reference = v_ref) THEN
      RAISE NOTICE 'Lugbe %: opening stock already entered -- stock left as it is', v_name;
      CONTINUE;
    END IF;

    v_before := (SELECT current_stock FROM products WHERE id = v_pid);
    v_delta := v_count.counted - v_before;
    UPDATE products SET current_stock = v_count.counted, updated_at = now() WHERE id = v_pid;
    INSERT INTO inventory_movements(factory_id, product_id, movement_type, quantity, reference, reason, user_id,
                                    quantity_before, quantity_after, created_at)
    VALUES (v_factory, v_pid, 'opening_balance', v_delta, v_ref,
            format('Lugbe Warehouse opening stock (1 Dec 2026): %s %s', v_count.counted, v_unit),
            auth.uid(), v_before, v_count.counted, v_at);

    v_done := v_done || jsonb_build_object('product', v_name, 'opening', v_count.counted,
                                           'was', v_before, 'adjusted_by', v_delta);
    RAISE NOTICE 'Lugbe %: opening % % (was %)', v_name, v_count.counted, v_unit, v_before;
  END LOOP;

  IF jsonb_array_length(v_done) > 0 THEN
    INSERT INTO audit_logs(user_id, factory_id, action, entity, entity_id, new_value)
    VALUES (auth.uid(), v_factory, 'stock_count', 'products', v_ref,
            jsonb_build_object('date', '2026-12-01', 'products', v_done,
                               'reason', 'Lugbe Warehouse opening stock, Bottle Water only (user, 2026-12-01)'));
  END IF;
END $$;
