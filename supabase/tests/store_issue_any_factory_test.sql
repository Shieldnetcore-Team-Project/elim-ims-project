-- ============================================================================
-- Acceptance tests: every factory's Store issues to every other factory's
-- PM / QC (20261201150000_store_issue_any_factory.sql)
-- ============================================================================

INSERT INTO auth.users(id, email) VALUES
  ('8a000000-0000-0000-0000-000000000001', 'store@lug8'),
  ('8a000000-0000-0000-0000-000000000002', 'qc@kub8'),
  ('8a000000-0000-0000-0000-000000000003', 'pm@kub8'),
  ('8a000000-0000-0000-0000-000000000004', 'qc@lug8'),
  ('8a000000-0000-0000-0000-000000000005', 'store@kub8');
INSERT INTO profiles(id, email, full_name, status, active_factory_id)
SELECT u.id, u.email, split_part(u.email, '@', 1), 'active',
       (SELECT id FROM factories WHERE code = CASE WHEN u.email LIKE '%@lug8' THEN 'lugbe' ELSE 'water' END)
  FROM auth.users u WHERE u.id::text LIKE '8a000000-%'
ON CONFLICT (id) DO UPDATE SET status = 'active', active_factory_id = EXCLUDED.active_factory_id;
DELETE FROM user_roles WHERE user_id::text LIKE '8a000000-%';
INSERT INTO user_roles(user_id, role, factory_id) VALUES
  ('8a000000-0000-0000-0000-000000000001', 'store_keeper', (SELECT id FROM factories WHERE code = 'lugbe')),
  ('8a000000-0000-0000-0000-000000000002', 'qc_officer',   (SELECT id FROM factories WHERE code = 'water')),
  ('8a000000-0000-0000-0000-000000000003', 'production',   (SELECT id FROM factories WHERE code = 'water')),
  ('8a000000-0000-0000-0000-000000000004', 'qc_officer',   (SELECT id FROM factories WHERE code = 'lugbe')),
  ('8a000000-0000-0000-0000-000000000005', 'store_keeper', (SELECT id FROM factories WHERE code = 'water'));
INSERT INTO raw_materials(id, factory_id, name, unit, current_stock, current_value, unit_cost) VALUES
  ('8c000000-0000-0000-0000-000000000001', (SELECT id FROM factories WHERE code = 'lugbe'), 'X8 Shrink Nylon', 'Roll', 100, 5000, 50),
  ('8c000000-0000-0000-0000-000000000002', (SELECT id FROM factories WHERE code = 'water'), 'X8 Shrink Nylon', 'Roll', 7, 350, 50),
  ('8c000000-0000-0000-0000-000000000003', (SELECT id FROM factories WHERE code = 'water'), 'X8 Caps', 'Carton', 50, 500, 10);
-- Caps: Kubwa counts pieces, Lugbe cartons (20261204310000); 1 per carton keeps these numbers.
UPDATE raw_materials SET pieces_per_bag = 1 WHERE id = '8c000000-0000-0000-0000-000000000003';

CREATE OR REPLACE FUNCTION pg_temp.check(p_ok boolean, p_msg text) RETURNS void LANGUAGE plpgsql AS $$
BEGIN IF p_ok IS NOT TRUE THEN RAISE EXCEPTION 'ASSERTION FAILED: %', p_msg; END IF; END;
$$;
CREATE OR REPLACE FUNCTION pg_temp.err(p_sql text) RETURNS text LANGUAGE plpgsql AS $$
BEGIN EXECUTE p_sql; RETURN NULL; EXCEPTION WHEN OTHERS THEN RETURN SQLERRM; END;
$$;

-- @@ Test 1: the Store sees PMs and QCs of every factory
DO $$
BEGIN
  PERFORM set_config('test.uid', '8a000000-0000-0000-0000-000000000001', false);
  PERFORM pg_temp.check(EXISTS (SELECT 1 FROM public.issue_recipients_all()
                                 WHERE id = '8a000000-0000-0000-0000-000000000002' AND department = 'quality_control' AND factory_code = 'water'), 'kubwa QC listed');
  PERFORM pg_temp.check(EXISTS (SELECT 1 FROM public.issue_recipients_all()
                                 WHERE id = '8a000000-0000-0000-0000-000000000003' AND department = 'production' AND factory_code = 'water'), 'kubwa PM listed');
  PERFORM pg_temp.check(EXISTS (SELECT 1 FROM public.issue_recipients_all()
                                 WHERE id = '8a000000-0000-0000-0000-000000000004' AND factory_code = 'lugbe'), 'lugbe QC listed');
END $$;

-- @@ Test 2: Lugbe Store -> a named Kubwa QC: out of Lugbe, into Kubwa QC's Received from Store
DO $$
DECLARE k uuid := '8c000000-0000-0000-0000-000000000002';
BEGIN
  PERFORM set_config('test.uid', '8a000000-0000-0000-0000-000000000001', false);
  PERFORM public.issue_raw_material(jsonb_build_object('material_id', '8c000000-0000-0000-0000-000000000001',
    'quantity', 10, 'to_factory', 'water', 'to_dept', 'quality_control',
    'issued_to_user', '8a000000-0000-0000-0000-000000000002', 'collected_by', 'Musa'));
  PERFORM pg_temp.check((SELECT current_stock FROM raw_materials WHERE id = '8c000000-0000-0000-0000-000000000001') = 90, 'lugbe store -10');
  PERFORM pg_temp.check((SELECT issued_to_department FROM raw_material_movements
                          WHERE material_id = '8c000000-0000-0000-0000-000000000001' AND quantity = 10) = 'kubwa', 'filed under Kubwa');
  -- Kubwa: in and straight on to that QC person; Kubwa Store stock ends where it was.
  PERFORM pg_temp.check((SELECT current_stock FROM raw_materials WHERE id = k) = 7, 'kubwa store unchanged');
  PERFORM pg_temp.check(EXISTS (SELECT 1 FROM raw_material_movements WHERE material_id = k AND movement_type = 'transferred'
                                   AND reason LIKE 'Received from Lugbe Store%'), 'arrived from Lugbe');
  PERFORM pg_temp.check(EXISTS (SELECT 1 FROM qc_store_receipts WHERE material_id = k
                                   AND issued_to_user = '8a000000-0000-0000-0000-000000000002'), 'waiting for the Kubwa QC person');
END $$;

-- @@ Test 3: Kubwa Store -> Lugbe PM (old lugbe_to still works) and -> Lugbe QC by name
DO $$
BEGIN
  PERFORM set_config('test.uid', '8a000000-0000-0000-0000-000000000005', false);
  PERFORM public.issue_raw_material(jsonb_build_object('material_id', '8c000000-0000-0000-0000-000000000003',
    'quantity', 5, 'issued_to_department', 'lugbe', 'lugbe_to', 'production'));
  PERFORM public.issue_raw_material(jsonb_build_object('material_id', '8c000000-0000-0000-0000-000000000003',
    'quantity', 3, 'to_factory', 'lugbe', 'to_dept', 'quality_control',
    'issued_to_user', '8a000000-0000-0000-0000-000000000004'));
  PERFORM pg_temp.check((SELECT current_stock FROM raw_materials WHERE id = '8c000000-0000-0000-0000-000000000003') = 42, 'kubwa store -8');
  PERFORM pg_temp.check((SELECT count(*) FROM raw_material_movements m JOIN raw_materials r ON r.id = m.material_id
                          WHERE r.factory_id = (SELECT id FROM factories WHERE code = 'lugbe') AND r.name = 'X8 Caps'
                            AND m.movement_type = 'transferred') = 2, 'both arrived in Lugbe');
END $$;

-- @@ Test 4: wrong person / own factory refused
DO $$
DECLARE e text;
BEGIN
  PERFORM set_config('test.uid', '8a000000-0000-0000-0000-000000000001', false);
  -- A Lugbe QC named as Kubwa QC.
  e := pg_temp.err($q$SELECT public.issue_raw_material('{"material_id":"8c000000-0000-0000-0000-000000000001","quantity":1,"to_factory":"water","to_dept":"quality_control","issued_to_user":"8a000000-0000-0000-0000-000000000004"}')$q$);
  PERFORM pg_temp.check(e LIKE '%not in Quality Control of Kubwa%', 'wrong factory person: ' || COALESCE(e, 'none'));
  -- Lugbe material "to Lugbe".
  e := pg_temp.err($q$SELECT public.issue_raw_material('{"material_id":"8c000000-0000-0000-0000-000000000001","quantity":1,"to_factory":"lugbe","to_dept":"production"}')$q$);
  PERFORM pg_temp.check(e LIKE '%already in that factory%', 'own factory: ' || COALESCE(e, 'none'));
END $$;

-- @@ Test 5: Lugbe Store -> Kubwa Store: waits for Kubwa Store to accept or send back (20261204240000, 20261204250000)
DO $$
DECLARE e text; k0 numeric; l0 numeric; v0 numeric; rid uuid;
BEGIN
  PERFORM set_config('test.uid', '8a000000-0000-0000-0000-000000000001', false);
  PERFORM pg_temp.check(EXISTS (SELECT 1 FROM public.issue_recipients_all()
                                 WHERE id = '8a000000-0000-0000-0000-000000000005' AND department = 'store'
                                   AND factory_code = 'water'), 'Kubwa Store person listed');
  e := pg_temp.err($q$SELECT public.issue_raw_material(jsonb_build_object('material_id', '8c000000-0000-0000-0000-000000000001',
         'quantity', 1, 'to_factory', 'water', 'to_dept', 'store', 'issued_to_user', '8a000000-0000-0000-0000-000000000002'))$q$);
  PERFORM pg_temp.check(e LIKE '%not in the Store%', 'QC refused as Store: ' || COALESCE(e, 'no error'));

  SELECT current_stock INTO l0 FROM raw_materials WHERE id = '8c000000-0000-0000-0000-000000000001';
  SELECT current_stock, current_value INTO k0, v0 FROM raw_materials WHERE id = '8c000000-0000-0000-0000-000000000002';
  PERFORM public.issue_raw_material(jsonb_build_object('material_id', '8c000000-0000-0000-0000-000000000001',
    'quantity', 5, 'to_factory', 'water', 'to_dept', 'store', 'issued_to_user', '8a000000-0000-0000-0000-000000000005',
    'reason', 'top up'));
  PERFORM pg_temp.check((SELECT current_stock FROM raw_materials WHERE id = '8c000000-0000-0000-0000-000000000001') = l0 - 5, 'Lugbe -5');
  PERFORM pg_temp.check((SELECT current_stock FROM raw_materials WHERE id = '8c000000-0000-0000-0000-000000000002') = k0, 'not in Kubwa yet');
  SELECT id INTO rid FROM store_transfer_receipts WHERE material_id = '8c000000-0000-0000-0000-000000000002' AND status = 'pending';
  PERFORM pg_temp.check(rid IS NOT NULL, 'pending receipt');
  PERFORM pg_temp.check((SELECT count(*) FROM public.store_transfers((SELECT id FROM factories WHERE code = 'lugbe')) WHERE id = rid AND direction = 'out') = 1, 'Lugbe sees it going out');
  e := pg_temp.err(format('SELECT public.accept_store_transfer(%L)', rid));
  PERFORM pg_temp.check(e IS NOT NULL, 'the issuer cannot accept');

  PERFORM set_config('test.uid', '8a000000-0000-0000-0000-000000000005', false);
  PERFORM pg_temp.check((SELECT count(*) FROM public.store_transfers((SELECT id FROM factories WHERE code = 'water')) WHERE id = rid AND direction = 'in') = 1, 'Kubwa sees it coming in');
  PERFORM public.accept_store_transfer(rid);
  PERFORM pg_temp.check((SELECT current_stock FROM raw_materials WHERE id = '8c000000-0000-0000-0000-000000000002') = k0 + 5, 'Kubwa Store +5');
  PERFORM pg_temp.check((SELECT current_value FROM raw_materials WHERE id = '8c000000-0000-0000-0000-000000000002') = v0 + 250, 'Kubwa value +250');
  PERFORM pg_temp.check(EXISTS (SELECT 1 FROM raw_material_movements WHERE material_id = '8c000000-0000-0000-0000-000000000002'
                                  AND movement_type = 'transferred' AND quantity = 5 AND reason LIKE 'Received from Lugbe Store — accepted by store%'),
                        'received line');
  PERFORM pg_temp.check(NOT EXISTS (SELECT 1 FROM qc_store_receipts WHERE material_id = '8c000000-0000-0000-0000-000000000002' AND quantity = 5), 'no QC receipt');

  -- Again, and sent back.
  PERFORM set_config('test.uid', '8a000000-0000-0000-0000-000000000001', false);
  PERFORM public.issue_raw_material(jsonb_build_object('material_id', '8c000000-0000-0000-0000-000000000001',
    'quantity', 3, 'to_factory', 'water', 'to_dept', 'store'));
  SELECT id INTO rid FROM store_transfer_receipts WHERE material_id = '8c000000-0000-0000-0000-000000000002' AND status = 'pending';
  PERFORM set_config('test.uid', '8a000000-0000-0000-0000-000000000005', false);
  PERFORM public.reject_store_transfer(rid, 'not ordered');
  PERFORM pg_temp.check((SELECT current_stock FROM raw_materials WHERE id = '8c000000-0000-0000-0000-000000000001') = l0 - 5, 'Lugbe got the 3 back');
  PERFORM pg_temp.check((SELECT current_stock FROM raw_materials WHERE id = '8c000000-0000-0000-0000-000000000002') = k0 + 5, 'Kubwa unchanged');
END $$;
