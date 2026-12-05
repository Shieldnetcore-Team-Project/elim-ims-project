-- ============================================================================
-- Ossai (Lugbe): change product selling prices and cost prices on Costing
-- ----------------------------------------------------------------------------
-- User (2026-12-05): "give ossai permission to change cost in costing page in
-- lugbe, enable him to change prices of products".
--
-- Until now only Admin / Chairman changed a product's price or cost
-- (20261101110000). This adds a per-account, per-factory grant:
--   product_price_editors (user_id, factory_id)
--     -> that account may change the selling price (unit_price) and the
--        cost price of that factory's products, on Costing -> Product Prices.
--   _can_price_product(user, factory) = Admin / Chairman, or a grant row.
-- Changed to use it (nothing else about them changes):
--   _products_admin_only_edit  unit_price follows _can_price_product; name,
--                              unit, SKU, category and type stay Admin only
--   set_product_prices         per product: _can_price_product
--   set_product_cost_price     per product: _can_price_product
-- Still Admin / Chairman only: add / rename / delete products, and
-- "the old price was a mistake" (reprice_posted_lines).
--
-- Ossai's account (Lugbe only, like 20261204140000): a grant row for Lugbe,
-- costing view / print / export and the page "Costing". Kubwa and every
-- other account: unchanged (no grant rows). Audit-logged. Safe to run again.
-- ============================================================================

CREATE TABLE IF NOT EXISTS public.product_price_editors (
  user_id    uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  factory_id uuid NOT NULL REFERENCES public.factories(id) ON DELETE CASCADE,
  granted_by uuid DEFAULT auth.uid() REFERENCES auth.users(id) ON DELETE SET NULL,
  granted_at timestamptz NOT NULL DEFAULT now(),
  PRIMARY KEY (user_id, factory_id)
);
ALTER TABLE public.product_price_editors ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.product_price_editors FROM anon;
GRANT SELECT ON public.product_price_editors TO authenticated;
DROP POLICY IF EXISTS product_price_editors_read ON public.product_price_editors;
CREATE POLICY product_price_editors_read ON public.product_price_editors
  FOR SELECT TO authenticated
  USING (user_id = auth.uid() OR public._is_product_admin(auth.uid()));

CREATE OR REPLACE FUNCTION public._can_price_product(p_user uuid, p_factory uuid)
RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public AS $$
  SELECT p_user IS NOT NULL AND (
    public._is_product_admin(p_user)
    OR EXISTS (SELECT 1 FROM product_price_editors e
                WHERE e.user_id = p_user AND e.factory_id = p_factory));
$$;
REVOKE ALL ON FUNCTION public._can_price_product(uuid, uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public._can_price_product(uuid, uuid) TO authenticated;

CREATE OR REPLACE FUNCTION public._products_admin_only_edit()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
BEGIN
  IF auth.uid() IS NOT NULL AND NOT public._is_product_admin(auth.uid())
     AND (NEW.name IS DISTINCT FROM OLD.name
          OR NEW.unit IS DISTINCT FROM OLD.unit
          OR NEW.sku IS DISTINCT FROM OLD.sku
          OR NEW.category_id IS DISTINCT FROM OLD.category_id
          OR NEW.product_type IS DISTINCT FROM OLD.product_type
          OR (NEW.unit_price IS DISTINCT FROM OLD.unit_price
              AND NOT public._can_price_product(auth.uid(), OLD.factory_id))) THEN
    RAISE EXCEPTION 'Only an administrator can change a product''s name, unit, price, category or type (Costing -> Product Prices)';
  END IF;
  RETURN NEW;
END;
$$;

CREATE OR REPLACE FUNCTION public.set_product_prices(p_prices jsonb)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE
  v_uid uuid := auth.uid();
  v_item jsonb;
  v_row products%ROWTYPE;
  v_price numeric;
  v_changed int := 0;
BEGIN
  IF NOT public._is_product_admin(v_uid)
     AND NOT EXISTS (SELECT 1 FROM product_price_editors WHERE user_id = v_uid) THEN
    RAISE EXCEPTION 'Only an administrator can change product prices';
  END IF;
  IF p_prices IS NULL OR jsonb_typeof(p_prices) <> 'array' THEN RAISE EXCEPTION 'No prices to save'; END IF;

  FOR v_item IN SELECT * FROM jsonb_array_elements(p_prices) LOOP
    v_price := NULLIF(v_item->>'unit_price', '')::numeric;
    IF v_price IS NULL OR v_price < 0 THEN RAISE EXCEPTION 'Every price must be zero or more'; END IF;
    SELECT * INTO v_row FROM products WHERE id = (v_item->>'id')::uuid FOR UPDATE;
    IF NOT FOUND THEN RAISE EXCEPTION 'Product not found'; END IF;
    IF NOT public._can_price_product(v_uid, v_row.factory_id) THEN
      RAISE EXCEPTION 'You cannot change the price of % (another factory''s product)', v_row.name;
    END IF;
    IF v_row.unit_price = v_price THEN CONTINUE; END IF;

    UPDATE products SET unit_price = v_price, updated_at = now() WHERE id = v_row.id;
    INSERT INTO audit_logs(user_id, factory_id, action, entity, entity_id, old_value, new_value)
    VALUES (v_uid, v_row.factory_id, 'set_product_price', 'products', v_row.id::text,
            jsonb_build_object('name', v_row.name, 'unit_price', v_row.unit_price),
            jsonb_build_object('name', v_row.name, 'unit_price', v_price));
    v_changed := v_changed + 1;
  END LOOP;

  RETURN jsonb_build_object('changed', v_changed);
END;
$$;
REVOKE ALL ON FUNCTION public.set_product_prices(jsonb) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.set_product_prices(jsonb) TO authenticated;

CREATE OR REPLACE FUNCTION public.set_product_cost_price(p_id uuid, p_cost numeric)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE
  v_uid uuid := auth.uid();
  v_row products%ROWTYPE;
BEGIN
  IF p_cost IS NULL OR p_cost < 0 THEN RAISE EXCEPTION 'Cost must be zero or more'; END IF;
  SELECT * INTO v_row FROM products WHERE id = p_id;
  IF NOT FOUND THEN RAISE EXCEPTION 'Product not found'; END IF;
  IF NOT public._can_price_product(v_uid, v_row.factory_id) THEN
    RAISE EXCEPTION 'Only an administrator can change a product cost price';
  END IF;
  IF v_row.cost_price IS NOT DISTINCT FROM p_cost THEN RETURN; END IF;

  UPDATE products SET cost_price = p_cost, updated_at = now() WHERE id = p_id;

  INSERT INTO audit_logs(user_id, factory_id, action, entity, entity_id, old_value, new_value)
  VALUES (v_uid, v_row.factory_id, 'set_product_cost', 'products', p_id::text,
          jsonb_build_object('name', v_row.name, 'cost_price', v_row.cost_price),
          jsonb_build_object('name', v_row.name, 'cost_price', p_cost));
END; $$;
REVOKE ALL ON FUNCTION public.set_product_cost_price(uuid, numeric) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.set_product_cost_price(uuid, numeric) TO authenticated;

-- Ossai's account, Lugbe only.
DO $$
DECLARE
  v_count int;
  v_user uuid;
  v_name text;
  v_status text;
  v_home uuid;
  v_factory uuid;
  v_list text;
BEGIN
  v_count := (SELECT count(*) FROM profiles
               WHERE COALESCE(full_name, '') ~* 'ossai' OR COALESCE(email, '') ~* 'ossai');
  IF v_count <> 1 THEN
    v_list := (SELECT string_agg(format('%s <%s> %s', full_name, email, status), '; ') FROM profiles
                WHERE COALESCE(full_name, '') ~* 'ossai' OR COALESCE(email, '') ~* 'ossai');
    RAISE NOTICE 'Skipped: % accounts match Ossai (%) -- nothing changed', v_count, COALESCE(v_list, 'none');
    RETURN;
  END IF;

  SELECT id, COALESCE(full_name, email), status, active_factory_id INTO v_user, v_name, v_status, v_home
    FROM profiles WHERE COALESCE(full_name, '') ~* 'ossai' OR COALESCE(email, '') ~* 'ossai';
  IF public._is_product_admin(v_user) THEN
    RAISE NOTICE 'Skipped: % is an Admin / Chairman -- already changes prices', v_name;
    RETURN;
  END IF;
  IF v_status IS DISTINCT FROM 'active' THEN
    RAISE NOTICE 'Skipped: % is "%" -- approve the account first, then run this again', v_name, v_status;
    RETURN;
  END IF;
  v_factory := (SELECT id FROM factories WHERE code = 'lugbe');
  IF v_factory IS NULL OR v_home IS DISTINCT FROM v_factory THEN
    RAISE NOTICE 'Skipped: % is not a Lugbe Factory account -- nothing changed (Kubwa is left as it is)', v_name;
    RETURN;
  END IF;

  INSERT INTO product_price_editors (user_id, factory_id) VALUES (v_user, v_factory)
  ON CONFLICT (user_id, factory_id) DO NOTHING;

  INSERT INTO permission_overrides (user_id, module, action, granted)
  SELECT v_user, 'costing'::module_key, a::action_key, true
    FROM unnest(ARRAY['view', 'print', 'export']) AS a
  ON CONFLICT (user_id, module, action) DO UPDATE SET granted = true, granted_at = now();

  INSERT INTO user_page_access (user_id, page_id, granted) VALUES (v_user, 'Costing', true)
  ON CONFLICT (user_id, page_id) DO UPDATE SET granted = true, granted_at = now();

  INSERT INTO audit_logs(user_id, factory_id, action, entity, entity_id, old_value, new_value)
  VALUES (auth.uid(), v_factory, 'grant_permission', 'product_price_editors', v_user::text, NULL,
          jsonb_build_object(
            'rights', jsonb_build_array('Lugbe product selling prices + cost prices', 'costing: view/print/export'),
            'pages', 'Costing',
            'reason', format('%s changes Lugbe product prices and costs (2026-12-05)', v_name)));
  RAISE NOTICE '% can now change Lugbe product prices and cost prices on Costing -> Product Prices', v_name;
END $$;

NOTIFY pgrst, 'reload schema';
