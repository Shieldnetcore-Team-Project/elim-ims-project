-- ============================================================================
-- Lugbe Warehouse: 1.5Ltr Bottled Water cleared off the system (3 Dec 2026)
-- ----------------------------------------------------------------------------
-- User (2026-12-03), on Warehouse -> Products report in Lugbe: "clear this
-- highlighted record off the system" -- the 1.5Ltr Bottled Water row
-- (opening 17, nothing in or out, balance 17).
--   * If nothing but its own Warehouse stock rows refers to it, the product
--     and those rows are deleted.
--   * If it is used anywhere else (a sale, posting, release, price ...), it
--     cannot be deleted without breaking that record, so its stock is set to
--     0 and it is switched off (inactive): it leaves the Products report,
--     the Warehouse lists and the product pickers.
-- The whole product row is kept in the audit log. Lugbe only (Kubwa's 1.5L
-- is not read or changed). Safe to run again.
-- ============================================================================

DO $$
DECLARE
  v_f uuid := (SELECT id FROM factories WHERE code = 'lugbe');
  v_ids uuid[];
  v_p products%ROWTYPE;
  v_moves jsonb;
  v_result text;
  c record;
  v_used boolean;
  v_used_in text[] := '{}';
BEGIN
  IF v_f IS NULL THEN
    RAISE EXCEPTION 'Lugbe Factory not found -- nothing changed';
  END IF;
  v_ids := ARRAY(SELECT id FROM products
                  WHERE factory_id = v_f
                    AND lower(regexp_replace(name, '[^a-zA-Z0-9]', '', 'g')) = '15ltrbottledwater');
  IF cardinality(v_ids) = 0 THEN
    RAISE NOTICE 'No 1.5Ltr Bottled Water in Lugbe (already cleared?) -- nothing changed';
    RETURN;
  ELSIF cardinality(v_ids) > 1 THEN
    RAISE NOTICE 'SKIPPED -- Lugbe has % products named 1.5Ltr Bottled Water; nothing changed', cardinality(v_ids);
    RETURN;
  END IF;
  SELECT * INTO v_p FROM products WHERE id = v_ids[1] FOR UPDATE;
  SELECT COALESCE(jsonb_agg(to_jsonb(m) ORDER BY m.created_at), '[]'::jsonb) INTO v_moves
    FROM inventory_movements m WHERE m.product_id = v_p.id;

  -- Every table that points at products (some delete their rows along with
  -- the product): any row for this one, other than its own stock movements,
  -- means it is in use.
  FOR c IN
    SELECT con.conrelid::regclass AS tbl, a.attname AS col
      FROM pg_constraint con
      JOIN pg_attribute a ON a.attrelid = con.conrelid AND a.attnum = con.conkey[1]
     WHERE con.contype = 'f' AND con.confrelid = 'public.products'::regclass
       AND array_length(con.conkey, 1) = 1
       AND con.conrelid <> 'public.inventory_movements'::regclass
  LOOP
    EXECUTE format('SELECT EXISTS (SELECT 1 FROM %s WHERE %I = $1)', c.tbl, c.col) INTO v_used USING v_p.id;
    IF v_used THEN
      v_used_in := v_used_in || (c.tbl::text || '.' || c.col);
    END IF;
  END LOOP;

  IF cardinality(v_used_in) = 0 THEN
    DELETE FROM inventory_movements WHERE product_id = v_p.id;
    DELETE FROM products WHERE id = v_p.id;
    v_result := 'deleted';
  ELSE
    -- Used elsewhere: empty it and switch it off.
    RAISE NOTICE '1.5Ltr Bottled Water is used in % -- not deleted', array_to_string(v_used_in, ', ');
    IF COALESCE(v_p.current_stock, 0) <> 0 THEN
      INSERT INTO inventory_movements (factory_id, product_id, movement_type, quantity, reference, reason, user_id,
                                       quantity_before, quantity_after)
      VALUES (v_f, v_p.id, 'adjusted', -v_p.current_stock, 'LUG-1.5L-CLEARED-2026-12-03',
              'Cleared off the system at the user''s request (3 Dec 2026)', auth.uid(), v_p.current_stock, 0);
    END IF;
    UPDATE products SET current_stock = 0, active = false, updated_at = now() WHERE id = v_p.id;
    v_result := 'emptied and switched off (used in ' || array_to_string(v_used_in, ', ') || ', so not deleted)';
  END IF;

  INSERT INTO audit_logs (user_id, factory_id, action, entity, entity_id, old_value, new_value)
  VALUES (auth.uid(), v_f, 'delete', 'products', v_p.id::text,
          to_jsonb(v_p) || jsonb_build_object('movements', v_moves),
          jsonb_build_object('result', v_result, 'reason', 'Cleared off the system at the user''s request (3 Dec 2026)'));
  RAISE NOTICE '1.5Ltr Bottled Water (stock %) %', v_p.current_stock, v_result;
END $$;
