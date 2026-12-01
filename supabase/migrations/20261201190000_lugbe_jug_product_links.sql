-- ============================================================================
-- Lugbe Retail Shop: "Jug + Water" in the product dropdown
-- ----------------------------------------------------------------------------
-- User (2026-12-01): "add jug + water in lugbe factory retail shop ... on the
-- dropdown of products to sale in retail".
-- The sale screen offers a dispenser twice -- "Jug + Water" (jug bought) and
-- "Dispenser Water" (empty handed in) -- for every product jug_products()
-- lists. That list needs the product linked to its jug type in
-- product_containers. Lugbe's setup copy (20261121140000) copied the jug types
-- (container_types) and the products, but not the links, so Lugbe's Dispenser
-- Water is not seen as coming in a jug and Jug + Water never shows.
-- This copies Kubwa's links onto Lugbe's own product and jug type of the same
-- name (same quantity per unit and role), then sets each Lugbe jug type's
-- prices from Lugbe's own products the usual way (_sync_jug_prices -- Jug +
-- Water = Dispenser Water's price + the Empty Jug's price).
-- Lugbe only: Kubwa's links are read, nothing in Kubwa changes. A link Lugbe
-- already has is kept; a product or jug type Lugbe doesn't have is reported.
-- Safe to run again.
-- ============================================================================

DO $$
DECLARE
  v_kubwa uuid := (SELECT id FROM factories WHERE code = 'water');
  v_lugbe uuid := (SELECT id FROM factories WHERE code = 'lugbe');
  v_link record;
  v_prod uuid;
  v_type uuid;
  v_added int := 0;
  v_types uuid[] := '{}';
BEGIN
  IF v_kubwa IS NULL OR v_lugbe IS NULL THEN
    RAISE NOTICE 'Kubwa or Lugbe Factory missing -- nothing changed';
    RETURN;
  END IF;

  FOR v_link IN
    SELECT pc.*, p.name AS product_name, ct.name AS type_name
      FROM product_containers pc
      JOIN products p ON p.id = pc.product_id
      JOIN container_types ct ON ct.id = pc.container_type_id
     WHERE p.factory_id = v_kubwa
  LOOP
    v_prod := (SELECT id FROM products
                WHERE factory_id = v_lugbe AND lower(btrim(name)) = lower(btrim(v_link.product_name))
                ORDER BY active DESC, created_at LIMIT 1);
    v_type := (SELECT id FROM container_types
                WHERE factory_id = v_lugbe AND lower(btrim(name)) = lower(btrim(v_link.type_name))
                ORDER BY active DESC, created_at LIMIT 1);
    IF v_prod IS NULL OR v_type IS NULL THEN
      RAISE NOTICE 'Not linked: Lugbe has no % "%"',
        CASE WHEN v_prod IS NULL THEN 'product' ELSE 'jug type' END,
        CASE WHEN v_prod IS NULL THEN v_link.product_name ELSE v_link.type_name END;
      CONTINUE;
    END IF;
    v_types := array_append(v_types, v_type);
    CONTINUE WHEN EXISTS (SELECT 1 FROM product_containers
                           WHERE product_id = v_prod AND container_type_id = v_type);
    -- Same row as Kubwa's (every column, e.g. quantity per unit and role),
    -- pointing at Lugbe's product and jug type.
    INSERT INTO product_containers
    SELECT (jsonb_populate_record(NULL::product_containers,
              to_jsonb(v_link) - 'product_name' - 'type_name'
              || jsonb_build_object('product_id', v_prod, 'container_type_id', v_type))).*;
    v_added := v_added + 1;
    RAISE NOTICE 'Linked Lugbe "%" to jug type "%"', v_link.product_name, v_link.type_name;
  END LOOP;

  -- Lugbe's jug prices from Lugbe's own product prices.
  IF to_regprocedure('public._sync_jug_prices(uuid)') IS NOT NULL THEN
    FOR v_type IN SELECT DISTINCT unnest(v_types) LOOP
      PERFORM public._sync_jug_prices(v_type);
    END LOOP;
  END IF;

  INSERT INTO audit_logs (user_id, factory_id, action, entity, entity_id, new_value)
  VALUES (auth.uid(), v_lugbe, 'create', 'product_containers', 'LUGBE-JUG-LINKS',
          jsonb_build_object('links_added', v_added,
                             'reason', 'Lugbe Retail Shop: Jug + Water in the sale dropdown (user, 2026-12-01)'));
  RAISE NOTICE 'Lugbe: % product-jug link(s) added; Jug + Water now shows for: %', v_added,
    COALESCE((SELECT string_agg(p.name || ' (Jug + Water ' || COALESCE(j.with_jar_price::text, '?') || ')', ', ')
                FROM products p, LATERAL public._product_jug(p.id) j
               WHERE p.factory_id = v_lugbe AND p.active), 'nothing -- check the notices above');
END $$;
