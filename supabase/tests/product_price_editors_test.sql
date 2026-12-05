-- ============================================================================
-- Acceptance tests: per-factory product price editors
-- (20261205100000_ossai_lugbe_product_prices.sql)
--
-- A price editor for factory A changes A's selling and cost prices, but not
-- factory B's, and never a name; an account with no grant is refused as before.
-- ============================================================================

INSERT INTO factories(id, code, name) VALUES
  ('f9200000-0000-0000-0000-000000000001', 'ppa', 'PP Factory A'),
  ('f9200000-0000-0000-0000-000000000002', 'ppb', 'PP Factory B');
INSERT INTO auth.users(id, email) VALUES
  ('a9200000-0000-0000-0000-000000000001', 'editor@pp'),
  ('a9200000-0000-0000-0000-000000000002', 'plain@pp');
INSERT INTO product_price_editors(user_id, factory_id) VALUES
  ('a9200000-0000-0000-0000-000000000001', 'f9200000-0000-0000-0000-000000000001');
INSERT INTO products(id, factory_id, name, unit, unit_price, cost_price, current_stock, product_type) VALUES
  ('b9200000-0000-0000-0000-000000000001', 'f9200000-0000-0000-0000-000000000001', 'PP A', 'Pack', 100, 50, 0, 'finished'),
  ('b9200000-0000-0000-0000-000000000002', 'f9200000-0000-0000-0000-000000000002', 'PP B', 'Pack', 100, 50, 0, 'finished');

CREATE OR REPLACE FUNCTION pg_temp.check(p_ok boolean, p_msg text) RETURNS void LANGUAGE plpgsql AS $$
BEGIN IF p_ok IS NOT TRUE THEN RAISE EXCEPTION 'ASSERTION FAILED: %', p_msg; END IF; END;
$$;
CREATE OR REPLACE FUNCTION pg_temp.err(p_sql text) RETURNS text LANGUAGE plpgsql AS $$
BEGIN EXECUTE p_sql; RETURN NULL; EXCEPTION WHEN OTHERS THEN RETURN SQLERRM; END;
$$;

-- @@ Test 1: the editor changes factory A's price and cost
DO $$
BEGIN
  PERFORM set_config('test.uid', 'a9200000-0000-0000-0000-000000000001', false);
  PERFORM public.set_product_prices('[{"id":"b9200000-0000-0000-0000-000000000001","unit_price":120}]'::jsonb);
  PERFORM public.set_product_cost_price('b9200000-0000-0000-0000-000000000001', 60);
  PERFORM pg_temp.check((SELECT unit_price FROM products WHERE id = 'b9200000-0000-0000-0000-000000000001') = 120, 'price saved');
  PERFORM pg_temp.check((SELECT cost_price FROM products WHERE id = 'b9200000-0000-0000-0000-000000000001') = 60, 'cost saved');
END $$;

-- @@ Test 2: not factory B, not a rename; an account with no grant refused
DO $$
DECLARE e text;
BEGIN
  PERFORM set_config('test.uid', 'a9200000-0000-0000-0000-000000000001', false);
  e := pg_temp.err($q$SELECT public.set_product_prices('[{"id":"b9200000-0000-0000-0000-000000000002","unit_price":120}]'::jsonb)$q$);
  PERFORM pg_temp.check(e LIKE '%another factory%', 'B price refused: ' || COALESCE(e, 'none'));
  e := pg_temp.err($q$SELECT public.set_product_cost_price('b9200000-0000-0000-0000-000000000002', 60)$q$);
  PERFORM pg_temp.check(e LIKE '%Only an administrator%', 'B cost refused: ' || COALESCE(e, 'none'));
  e := pg_temp.err($q$SELECT public.delete_product('b9200000-0000-0000-0000-000000000002')$q$);
  PERFORM pg_temp.check(e LIKE '%Only an administrator%', 'B delete refused: ' || COALESCE(e, 'none'));

  PERFORM set_config('test.uid', 'a9200000-0000-0000-0000-000000000002', false);
  e := pg_temp.err($q$SELECT public.set_product_prices('[{"id":"b9200000-0000-0000-0000-000000000001","unit_price":130}]'::jsonb)$q$);
  PERFORM pg_temp.check(e LIKE '%Only an administrator%', 'no grant refused: ' || COALESCE(e, 'none'));
  PERFORM pg_temp.check((SELECT unit_price FROM products WHERE id = 'b9200000-0000-0000-0000-000000000002') = 100, 'B unchanged');
END $$;

-- @@ Test 3: the editor renames, adds and deletes factory A's products; B's name stays
DO $$
DECLARE r jsonb;
BEGIN
  PERFORM set_config('test.uid', 'a9200000-0000-0000-0000-000000000001', false);
  UPDATE products SET name = 'PP A renamed', unit = 'Bag' WHERE id = 'b9200000-0000-0000-0000-000000000001';
  PERFORM pg_temp.check((SELECT name FROM products WHERE id = 'b9200000-0000-0000-0000-000000000001') = 'PP A renamed', 'renamed');
  PERFORM pg_temp.check(pg_temp.err($q$UPDATE products SET name = 'X' WHERE id = 'b9200000-0000-0000-0000-000000000002'$q$) LIKE '%Only an administrator%', 'B rename refused');
  INSERT INTO products(id, factory_id, name, unit, unit_price, cost_price, current_stock, product_type, active)
  VALUES ('b9200000-0000-0000-0000-000000000003', 'f9200000-0000-0000-0000-000000000001', 'PP New', 'Pack', 10, 5, 0, 'finished', true);
  r := public.delete_product('b9200000-0000-0000-0000-000000000003');
  PERFORM pg_temp.check(r->>'mode' = 'deleted', 'deleted: ' || r::text);
END $$;
