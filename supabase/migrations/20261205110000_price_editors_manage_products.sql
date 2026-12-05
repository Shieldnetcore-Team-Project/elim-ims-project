-- ============================================================================
-- Price editors (Ossai, Lugbe) manage their factory's products on Costing
-- ----------------------------------------------------------------------------
-- User (2026-12-05), after 20261205100000: "ossai should be able to edit and
-- delete product" -- the same Costing -> Product Prices screen the
-- administrator has: Add product, the pencil (name, unit, SKU, category,
-- type, selling price, cost price) and the bin.
--
-- For an account in product_price_editors, on that factory's products only:
--   _products_admin_only_edit  every field (as the administrator)
--   products RLS               insert / update rows of that factory
--   delete_product             allowed (same stock checks as before)
-- Kubwa and everyone with no grant row: unchanged.
-- "The old price was a mistake" repricing stays Admin / Chairman only.
-- Jug + Water stays the sum of Dispenser Water + Empty Jug (it is not a
-- product of its own), so changing either of those changes it.
-- ============================================================================

CREATE OR REPLACE FUNCTION public._products_admin_only_edit()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
BEGIN
  IF auth.uid() IS NOT NULL
     AND NOT public._can_price_product(auth.uid(), OLD.factory_id)
     AND (NEW.name IS DISTINCT FROM OLD.name
          OR NEW.unit IS DISTINCT FROM OLD.unit
          OR NEW.unit_price IS DISTINCT FROM OLD.unit_price
          OR NEW.sku IS DISTINCT FROM OLD.sku
          OR NEW.category_id IS DISTINCT FROM OLD.category_id
          OR NEW.product_type IS DISTINCT FROM OLD.product_type) THEN
    RAISE EXCEPTION 'Only an administrator can change a product''s name, unit, price, category or type (Costing -> Product Prices)';
  END IF;
  -- A factory's price editor can't move a product to another factory.
  IF auth.uid() IS NOT NULL AND NOT public._is_product_admin(auth.uid())
     AND NEW.factory_id IS DISTINCT FROM OLD.factory_id THEN
    RAISE EXCEPTION 'Only an administrator can move a product to another factory';
  END IF;
  RETURN NEW;
END;
$$;

DROP POLICY IF EXISTS "price editors insert products" ON public.products;
CREATE POLICY "price editors insert products" ON public.products FOR INSERT TO authenticated
  WITH CHECK (public._can_price_product(auth.uid(), factory_id));
DROP POLICY IF EXISTS "price editors update products" ON public.products;
CREATE POLICY "price editors update products" ON public.products FOR UPDATE TO authenticated
  USING (public._can_price_product(auth.uid(), factory_id))
  WITH CHECK (public._can_price_product(auth.uid(), factory_id));
DROP POLICY IF EXISTS "price editors read products" ON public.products;
CREATE POLICY "price editors read products" ON public.products FOR SELECT TO authenticated
  USING (public._can_price_product(auth.uid(), factory_id));

CREATE OR REPLACE FUNCTION public.delete_product(p_id uuid)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE
  v_uid uuid := auth.uid();
  v_row products%ROWTYPE;
  v_fk record;
  v_used boolean := false;
  v_held numeric;
BEGIN
  SELECT * INTO v_row FROM products WHERE id = p_id FOR UPDATE;
  IF NOT FOUND THEN
    IF NOT public._is_product_admin(v_uid) THEN
      RAISE EXCEPTION 'Only an administrator can delete products';
    END IF;
    RAISE EXCEPTION 'Product not found';
  END IF;
  IF NOT public._can_price_product(v_uid, v_row.factory_id) THEN
    RAISE EXCEPTION 'Only an administrator can delete products';
  END IF;
  IF COALESCE(v_row.current_stock, 0) <> 0 THEN
    RAISE EXCEPTION '% still has % % in the Warehouse -- move or clear that stock first',
      v_row.name, trim_scale(v_row.current_stock), COALESCE(v_row.unit, '');
  END IF;
  v_held := COALESCE((SELECT SUM(quantity) FROM rep_stock WHERE product_id = p_id), 0);
  IF v_held <> 0 THEN
    RAISE EXCEPTION 'Marketers / the shop still hold % % of % -- clear that first',
      trim_scale(v_held), COALESCE(v_row.unit, ''), v_row.name;
  END IF;

  -- Anything that refers to it (one-column foreign keys to products).
  FOR v_fk IN
    SELECT c.conrelid::regclass AS tbl, a.attname AS col
      FROM pg_constraint c
      JOIN pg_attribute a ON a.attrelid = c.conrelid AND a.attnum = c.conkey[1]
     WHERE c.contype = 'f' AND c.confrelid = 'public.products'::regclass AND array_length(c.conkey, 1) = 1
  LOOP
    EXECUTE format('SELECT EXISTS (SELECT 1 FROM %s WHERE %I = $1)', v_fk.tbl, v_fk.col) INTO v_used USING p_id;
    EXIT WHEN v_used;
  END LOOP;
  -- Ledger rows that name a product without a foreign key.
  v_used := v_used
    OR EXISTS (SELECT 1 FROM container_movements WHERE product_id = p_id)
    OR EXISTS (SELECT 1 FROM sale_items WHERE product_id = p_id);

  IF v_used THEN
    UPDATE products SET active = false, updated_at = now() WHERE id = p_id;
  ELSE
    DELETE FROM products WHERE id = p_id;
  END IF;

  INSERT INTO audit_logs(user_id, factory_id, action, entity, entity_id, old_value, new_value)
  VALUES (v_uid, v_row.factory_id, CASE WHEN v_used THEN 'deactivate' ELSE 'delete' END, 'products', p_id::text,
          to_jsonb(v_row),
          jsonb_build_object('mode', CASE WHEN v_used THEN 'deactivated (has history)' ELSE 'deleted' END));
  RETURN jsonb_build_object('mode', CASE WHEN v_used THEN 'deactivated' ELSE 'deleted' END, 'name', v_row.name);
END;
$$;
REVOKE ALL ON FUNCTION public.delete_product(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.delete_product(uuid) TO authenticated;

NOTIFY pgrst, 'reload schema';
