-- ============================================================================
-- Acceptance tests: 20261210140000_jug_party_list.sql
-- Every active marketer, the shop and every registered distributor is listed,
-- 0 where nothing moved; jugs taken to a distributor and back are counted.
-- ============================================================================

INSERT INTO auth.users(id, email) VALUES ('ae400000-0000-0000-0000-000000000001', 'admin@jpl');
INSERT INTO user_roles(user_id, role, factory_id) VALUES
  ('ae400000-0000-0000-0000-000000000001', 'super_admin', NULL)
ON CONFLICT DO NOTHING;
INSERT INTO container_types(id, factory_id, name)
SELECT 'e4400000-0000-0000-0000-000000000001', id, 'JPL Dispenser Jug' FROM factories WHERE code = 'lugbe';
INSERT INTO sales_reps(id, factory_id, full_name, status, kind)
SELECT 'c4400000-0000-0000-0000-000000000001', id, 'JPL Quiet Marketer', 'active', 'rep' FROM factories WHERE code = 'lugbe';
INSERT INTO customers(id, factory_id, name, registered)
SELECT 'c4400000-0000-0000-0000-000000000002', id, 'JPL Office', true FROM factories WHERE code = 'lugbe';
INSERT INTO customers(id, factory_id, name, registered)
SELECT 'c4400000-0000-0000-0000-000000000003', id, 'JPL Quiet Office', true FROM factories WHERE code = 'lugbe';
INSERT INTO customers(id, factory_id, name, registered, removed_at)
SELECT 'c4400000-0000-0000-0000-000000000004', id, 'JPL Removed', false, now() FROM factories WHERE code = 'lugbe';
SELECT set_config('test.uid', 'ae400000-0000-0000-0000-000000000001', false);

CREATE OR REPLACE FUNCTION pg_temp.check(p_ok boolean, p_msg text) RETURNS void LANGUAGE plpgsql AS $$
BEGIN IF p_ok IS NOT TRUE THEN RAISE EXCEPTION 'ASSERTION FAILED: %', p_msg; END IF; END;
$$;

-- @@ Test 1: everyone listed; a distributor's jugs counted
DO $$
DECLARE
  l uuid := (SELECT id FROM factories WHERE code = 'lugbe');
  r record;
BEGIN
  INSERT INTO container_movements(factory_id, container_type_id, quantity, from_type, to_type, to_id, source, created_at)
  VALUES (l, 'e4400000-0000-0000-0000-000000000001', 6, 'warehouse', 'customer', 'c4400000-0000-0000-0000-000000000002', 'sale', now() - interval '3 days');
  INSERT INTO container_movements(factory_id, container_type_id, quantity, from_type, from_id, to_type, source, created_at)
  VALUES (l, 'e4400000-0000-0000-0000-000000000001', 2, 'customer', 'c4400000-0000-0000-0000-000000000002', 'qc', 'return', now());

  SELECT * INTO r FROM public.jug_party_list(l, CURRENT_DATE - 1, CURRENT_DATE)
   WHERE holder_id = 'c4400000-0000-0000-0000-000000000002';
  PERFORM pg_temp.check(r.holder_kind = 'customer' AND r.opening = 6 AND r.given = 0 AND r.returned = 2 AND r.held = 4,
                        'distributor: ' || row_to_json(r)::text);
  PERFORM pg_temp.check(EXISTS (SELECT 1 FROM public.jug_party_list(l, CURRENT_DATE - 1, CURRENT_DATE)
                                 WHERE holder_id = 'c4400000-0000-0000-0000-000000000001' AND holder_kind = 'rep'
                                   AND held = 0), 'quiet marketer listed with 0');
  PERFORM pg_temp.check(EXISTS (SELECT 1 FROM public.jug_party_list(l, CURRENT_DATE - 1, CURRENT_DATE)
                                 WHERE holder_id = 'c4400000-0000-0000-0000-000000000003'), 'quiet office listed');
  PERFORM pg_temp.check(NOT EXISTS (SELECT 1 FROM public.jug_party_list(l, CURRENT_DATE - 1, CURRENT_DATE)
                                     WHERE holder_id = 'c4400000-0000-0000-0000-000000000004'), 'removed one left out');
  PERFORM pg_temp.check(NOT EXISTS (SELECT 1 FROM public.jug_party_list(l, CURRENT_DATE - 1, CURRENT_DATE) x
                                     JOIN customers c ON c.id = x.holder_id
                                     WHERE c.factory_id <> l), 'own factory only');
END $$;
