-- ============================================================================
-- Acceptance tests: 20261210120000_new_material_in_both_stores.sql
-- A Store adds a material -> the other factory's Store has it too (0 stock);
-- restock adds, an issue to the Kubwa Store takes it off Lugbe, Kubwa
-- accepts it onto that material.
-- ============================================================================

INSERT INTO auth.users(id, email) VALUES
  ('8b100000-0000-0000-0000-000000000001', 'store@lugnm'),
  ('8b100000-0000-0000-0000-000000000002', 'store@kubnm');
INSERT INTO profiles(id, email, full_name, status, active_factory_id)
SELECT u.id, u.email, split_part(u.email, '@', 1), 'active',
       (SELECT id FROM factories WHERE code = CASE WHEN u.email LIKE '%@lugnm' THEN 'lugbe' ELSE 'water' END)
  FROM auth.users u WHERE u.id::text LIKE '8b100000-%'
ON CONFLICT (id) DO UPDATE SET status = 'active', active_factory_id = EXCLUDED.active_factory_id;
INSERT INTO user_roles(user_id, role, factory_id) VALUES
  ('8b100000-0000-0000-0000-000000000001', 'store_keeper', (SELECT id FROM factories WHERE code = 'lugbe')),
  ('8b100000-0000-0000-0000-000000000002', 'store_keeper', (SELECT id FROM factories WHERE code = 'water'));

CREATE OR REPLACE FUNCTION pg_temp.check(p_ok boolean, p_msg text) RETURNS void LANGUAGE plpgsql AS $$
BEGIN IF p_ok IS NOT TRUE THEN RAISE EXCEPTION 'ASSERTION FAILED: %', p_msg; END IF; END;
$$;

-- @@ Test 1: new in Lugbe -> set up in Kubwa; restock, issue, accept
DO $$
DECLARE
  l uuid := (SELECT id FROM factories WHERE code = 'lugbe');
  k uuid := (SELECT id FROM factories WHERE code = 'water');
  m uuid; km uuid; rid uuid;
BEGIN
  PERFORM set_config('test.uid', '8b100000-0000-0000-0000-000000000001', false);
  INSERT INTO raw_materials(factory_id, name, unit, current_stock, current_value, unit_cost, material_code)
  VALUES (l, 'NM Label Roll', 'Roll', 0, 0, 0, 'NMLR-1') RETURNING id INTO m;
  km := (SELECT id FROM raw_materials WHERE factory_id = k AND name = 'NM Label Roll');
  PERFORM pg_temp.check(km IS NOT NULL, 'set up in Kubwa');
  PERFORM pg_temp.check((SELECT current_stock = 0 AND current_value = 0 AND unit = 'Roll' AND material_code = 'NMLR-1'
                           FROM raw_materials WHERE id = km), 'Kubwa copy: 0 stock, same unit and code');

  PERFORM public.restock_raw_material(jsonb_build_object('material_id', m, 'quantity', 40, 'unit_cost', 100));
  PERFORM pg_temp.check((SELECT current_stock FROM raw_materials WHERE id = m) = 40, 'restock adds');

  PERFORM public.issue_raw_material(jsonb_build_object('material_id', m, 'quantity', 15, 'to_factory', 'water',
            'to_dept', 'store', 'issued_to_user', '8b100000-0000-0000-0000-000000000002'));
  PERFORM pg_temp.check((SELECT current_stock FROM raw_materials WHERE id = m) = 25, 'issue takes it off Lugbe');
  rid := (SELECT id FROM store_transfer_receipts WHERE source_material_id = m AND status = 'pending');
  PERFORM pg_temp.check((SELECT material_id FROM store_transfer_receipts WHERE id = rid) = km, 'lands on the Kubwa copy');

  PERFORM set_config('test.uid', '8b100000-0000-0000-0000-000000000002', false);
  PERFORM public.accept_store_transfer(rid);
  PERFORM pg_temp.check((SELECT current_stock FROM raw_materials WHERE id = km) = 15, 'Kubwa accepts 15');
  PERFORM pg_temp.check((SELECT count(*) FROM raw_materials WHERE factory_id = k AND name = 'NM Label Roll') = 1, 'one in Kubwa');
END $$;

-- @@ Test 2: Kubwa -> Lugbe too; never a second one
DO $$
DECLARE
  l uuid := (SELECT id FROM factories WHERE code = 'lugbe');
  k uuid := (SELECT id FROM factories WHERE code = 'water');
BEGIN
  INSERT INTO raw_materials(factory_id, name, unit, current_stock) VALUES (k, 'NM Glue', 'Tin', 3);
  PERFORM pg_temp.check((SELECT current_stock FROM raw_materials WHERE factory_id = l AND name = 'NM Glue') = 0, 'Kubwa material set up in Lugbe, 0 stock');
  INSERT INTO raw_materials(factory_id, name, unit, current_stock) VALUES (l, ' nm glue', 'Tin', 0);
  PERFORM pg_temp.check((SELECT count(*) FROM raw_materials WHERE factory_id = k AND lower(btrim(name)) = 'nm glue') = 1, 'no duplicate in Kubwa');
  PERFORM pg_temp.check((SELECT count(*) FROM raw_materials WHERE factory_id = l AND lower(btrim(name)) = 'nm glue') = 2, 'the copy plus the one typed again');
  PERFORM pg_temp.check((SELECT current_stock FROM raw_materials WHERE factory_id = k AND name = 'NM Glue') = 3, 'Kubwa stock untouched');
END $$;
