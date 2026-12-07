-- Acceptance test: 20261207120000 -- correct and repost a Chairman's gift.
INSERT INTO factories(id, code, name) VALUES ('f9e90000-0000-0000-0000-000000000001', 'ccgfac', 'CCG Factory');
INSERT INTO auth.users(id, email) VALUES ('a9e90000-0000-0000-0000-000000000001', 'admin@ccg'), ('a9e90000-0000-0000-0000-000000000002', 'kemi@ccg');
DELETE FROM user_roles WHERE user_id::text LIKE 'a9e90000%';
INSERT INTO user_roles(user_id, role, factory_id) VALUES
  ('a9e90000-0000-0000-0000-000000000001', 'super_admin', NULL),
  ('a9e90000-0000-0000-0000-000000000002', 'store_officer', 'f9e90000-0000-0000-0000-000000000001');
INSERT INTO user_product_rules(user_id, name_pattern, label) VALUES ('a9e90000-0000-0000-0000-000000000002', 'bottled water', 'Bottles');
INSERT INTO products(id, factory_id, name, unit, unit_price, current_stock, product_type) VALUES
  ('b9e90000-0000-0000-0000-000000000001', 'f9e90000-0000-0000-0000-000000000001', 'CCG 50cl Bottled Water', 'Pack', 1000, 100, 'finished'),
  ('b9e90000-0000-0000-0000-000000000002', 'f9e90000-0000-0000-0000-000000000001', 'CCG 75cl Bottled Water', 'Pack', 1500, 100, 'finished'),
  ('b9e90000-0000-0000-0000-000000000003', 'f9e90000-0000-0000-0000-000000000001', 'CCG Sachet Water', 'Bag', 300, 100, 'finished');

CREATE OR REPLACE FUNCTION pg_temp.check(p_ok boolean, p_msg text) RETURNS void LANGUAGE plpgsql AS $$
BEGIN IF p_ok IS NOT TRUE THEN RAISE EXCEPTION 'ASSERTION FAILED: %', p_msg; END IF; END;
$$;
CREATE OR REPLACE FUNCTION pg_temp.stock() RETURNS text LANGUAGE sql AS $$
  SELECT string_agg(trim_scale(current_stock)::text, '/' ORDER BY id) FROM products WHERE factory_id = 'f9e90000-0000-0000-0000-000000000001';
$$;
CREATE OR REPLACE FUNCTION pg_temp.fix(p_items jsonb, p_reason text DEFAULT 'wrong name') RETURNS text LANGUAGE plpgsql AS $$
BEGIN
  PERFORM public.correct_chairmans_gift((SELECT id FROM chairmans_gifts WHERE factory_id = 'f9e90000-0000-0000-0000-000000000001'),
    jsonb_build_object('recipient', 'Christmas gift', 'reason', p_reason, 'items', p_items));
  RETURN 'ok';
EXCEPTION WHEN others THEN RETURN SQLERRM;
END;
$$;

SELECT set_config('test.uid', 'a9e90000-0000-0000-0000-000000000002', false);
SELECT public.post_chairmans_gift('{"factory_id":"f9e90000-0000-0000-0000-000000000001","recipient":"Home Use","items":[
  {"product_id":"b9e90000-0000-0000-0000-000000000001","quantity":5},{"product_id":"b9e90000-0000-0000-0000-000000000002","quantity":5}]}'::jsonb);
SELECT set_config('test.uid', 'a9e90000-0000-0000-0000-000000000001', false);
-- Posted an hour ago, with a later movement after it; the price has gone up since.
UPDATE chairmans_gifts SET created_at = now() - interval '1 hour' WHERE factory_id = 'f9e90000-0000-0000-0000-000000000001';
UPDATE inventory_movements SET created_at = now() - interval '1 hour' WHERE factory_id = 'f9e90000-0000-0000-0000-000000000001';
INSERT INTO inventory_movements(factory_id, product_id, movement_type, quantity, reference, reason, quantity_before, quantity_after)
SELECT factory_id, id, 'received', 10, 'CCG-IN', 'in', current_stock, current_stock + 10 FROM products WHERE factory_id = 'f9e90000-0000-0000-0000-000000000001';
UPDATE products SET current_stock = current_stock + 10, unit_price = unit_price * 2 WHERE factory_id = 'f9e90000-0000-0000-0000-000000000001';
SELECT set_config('test.uid', 'a9e90000-0000-0000-0000-000000000002', false);

-- @@ Test 1: Home Use -> Christmas gift: the name only, same number, no stock moved
DO $$
DECLARE n text := (SELECT gift_number FROM chairmans_gifts WHERE recipient = 'Home Use'); r record; v text;
BEGIN
  v := pg_temp.fix('[{"product_id":"b9e90000-0000-0000-0000-000000000001","quantity":5},{"product_id":"b9e90000-0000-0000-0000-000000000002","quantity":5}]');
  PERFORM pg_temp.check(v = 'ok', v);
  SELECT * INTO r FROM public.warehouse_transactions('f9e90000-0000-0000-0000-000000000001', 50) WHERE kind = 'gift';
  PERFORM pg_temp.check(r.reference = n AND r.party LIKE '%Christmas gift' AND r.status = 'corrected', row_to_json(r)::text);
  PERFORM pg_temp.check(pg_temp.stock() = '105/105/110', pg_temp.stock());
  PERFORM pg_temp.check((SELECT total_value FROM chairmans_gifts WHERE gift_number = n) = 12500, 'price as posted');
  PERFORM pg_temp.check((SELECT count(*) FROM inventory_movements WHERE reference = n AND reason = 'Chairman''s gift to Christmas gift') = 2, 'stock lines renamed');
  PERFORM pg_temp.check((SELECT old_value->>'recipient' FROM audit_logs WHERE action = 'correct_chairmans_gift') = 'Home Use', 'audit keeps the old one');
END $$;

-- @@ Test 2: 50cl 5 -> 2, 75cl taken off, sachet added (by the Admin); stock, the day's lines and the report agree
DO $$
DECLARE f uuid := 'f9e90000-0000-0000-0000-000000000001'; v text; r record; m record;
BEGIN
  v := pg_temp.fix('[{"product_id":"b9e90000-0000-0000-0000-000000000001","quantity":5},{"product_id":"b9e90000-0000-0000-0000-000000000003","quantity":4}]');
  PERFORM pg_temp.check(v LIKE '%not one of your products%' AND pg_temp.stock() = '105/105/110', 'officer: ' || v || ' ' || pg_temp.stock());
  PERFORM set_config('test.uid', 'a9e90000-0000-0000-0000-000000000001', false);
  v := pg_temp.fix('[{"product_id":"b9e90000-0000-0000-0000-000000000001","quantity":2},{"product_id":"b9e90000-0000-0000-0000-000000000003","quantity":4}]');
  PERFORM pg_temp.check(v = 'ok' AND pg_temp.stock() = '108/110/106', v || ' ' || pg_temp.stock());
  SELECT string_agg(trim_scale(quantity_before) || '>' || trim_scale(quantity_after), ' ' ORDER BY product_id, created_at) INTO v
    FROM inventory_movements WHERE factory_id = f;
  PERFORM pg_temp.check(v = '100>98 98>108 100>110 100>96 96>106', v);
  FOR r IN SELECT * FROM public.warehouse_products_report(f, (now() AT TIME ZONE 'Africa/Lagos')::date - 1, (now() AT TIME ZONE 'Africa/Lagos')::date) LOOP
    PERFORM pg_temp.check(r.opening = 100 AND r.qty_in = 10 AND r.balance = 110 - r.gift
      AND r.gift = CASE WHEN r.product_name LIKE '%50cl%' THEN 2 WHEN r.product_name LIKE '%Sachet%' THEN 4 ELSE 0 END, row_to_json(r)::text);
  END LOOP;
  PERFORM pg_temp.check((SELECT total_value FROM chairmans_gifts WHERE factory_id = f) = 2 * 1000 + 4 * 600, 'value');
END $$;

-- @@ Test 3: no reason, no stock or no products is refused
DO $$
DECLARE v text;
BEGIN
  v := pg_temp.fix('[{"product_id":"b9e90000-0000-0000-0000-000000000001","quantity":2}]', '  ');
  PERFORM pg_temp.check(v LIKE '%reason%', v);
  v := pg_temp.fix('[{"product_id":"b9e90000-0000-0000-0000-000000000001","quantity":5000}]');
  PERFORM pg_temp.check(v LIKE '%Insufficient warehouse stock%', v);
  v := pg_temp.fix('[]');
  PERFORM pg_temp.check(v LIKE '%at least one product%', v);
  PERFORM pg_temp.check(pg_temp.stock() = '108/110/106', pg_temp.stock());
END $$;
