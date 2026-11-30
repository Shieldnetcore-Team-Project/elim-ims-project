-- ============================================================================
-- Acceptance tests: users kept per factory (20261130100000_users_per_factory.sql)
-- ============================================================================

INSERT INTO auth.users(id, email) VALUES
  ('4b000000-0000-0000-0000-000000000001', 'chair@upf'),
  ('4b000000-0000-0000-0000-000000000002', 'lugbeadmin@upf'),
  ('4b000000-0000-0000-0000-000000000003', 'new1@upf'),
  ('4b000000-0000-0000-0000-000000000004', 'new2@upf'),
  ('4b000000-0000-0000-0000-000000000005', 'new3@upf');
INSERT INTO profiles(id, email, full_name)
SELECT u.id, u.email, split_part(u.email, '@', 1) FROM auth.users u
 WHERE u.id::text LIKE '4b000000-%' AND NOT EXISTS (SELECT 1 FROM profiles p WHERE p.id = u.id);
UPDATE profiles SET status = 'pending' WHERE id::text LIKE '4b000000-%';
UPDATE profiles SET status = 'active', active_factory_id = (SELECT id FROM factories WHERE code = 'lugbe')
 WHERE id = '4b000000-0000-0000-0000-000000000002';
UPDATE profiles SET status = 'active' WHERE id = '4b000000-0000-0000-0000-000000000001';
DELETE FROM user_roles WHERE user_id::text LIKE '4b000000-%';
INSERT INTO user_roles(user_id, role, factory_id) VALUES
  ('4b000000-0000-0000-0000-000000000001', 'chairman', NULL),
  ('4b000000-0000-0000-0000-000000000002', 'store_keeper', (SELECT id FROM factories WHERE code = 'lugbe'));
-- A Lugbe user who may create accounts, but is not Chairman/Admin.
INSERT INTO permission_overrides(user_id, module, action, granted)
VALUES ('4b000000-0000-0000-0000-000000000002', 'account-approvals', 'create', true);

CREATE OR REPLACE FUNCTION pg_temp.check(p_ok boolean, p_msg text) RETURNS void LANGUAGE plpgsql AS $$
BEGIN IF p_ok IS NOT TRUE THEN RAISE EXCEPTION 'ASSERTION FAILED: %', p_msg; END IF; END;
$$;
CREATE OR REPLACE FUNCTION pg_temp.err(p_sql text) RETURNS text LANGUAGE plpgsql AS $$
BEGIN EXECUTE p_sql; RETURN NULL; EXCEPTION WHEN OTHERS THEN RETURN SQLERRM; END;
$$;

-- @@ Test 1: Chairman creates users in any factory, Jos included
DO $$
BEGIN
  PERFORM set_config('test.uid', '4b000000-0000-0000-0000-000000000001', false);
  PERFORM public.admin_provision_user('4b000000-0000-0000-0000-000000000003', 'store_keeper', 'Store',
    (SELECT id FROM factories WHERE code = 'jos'), 'WATER');
  PERFORM pg_temp.check((SELECT active_factory_id = (SELECT id FROM factories WHERE code = 'jos')
                           FROM profiles WHERE id = '4b000000-0000-0000-0000-000000000003'), 'home = Jos');
END $$;

-- @@ Test 2: a Lugbe admin creates users in Lugbe only
DO $$
DECLARE e text;
BEGIN
  PERFORM set_config('test.uid', '4b000000-0000-0000-0000-000000000002', false);
  e := pg_temp.err(format('SELECT public.admin_provision_user(%L, %L, NULL, %L, NULL)',
         '4b000000-0000-0000-0000-000000000004', 'store_keeper', (SELECT id FROM factories WHERE code = 'water')));
  PERFORM pg_temp.check(e LIKE '%factories you work in%', 'refused in Kubwa: ' || COALESCE(e, 'no error'));
  PERFORM public.admin_provision_user('4b000000-0000-0000-0000-000000000005', 'store_keeper', NULL,
    (SELECT id FROM factories WHERE code = 'lugbe'), NULL);
  PERFORM pg_temp.check((SELECT status FROM profiles WHERE id = '4b000000-0000-0000-0000-000000000005') = 'active', 'created in Lugbe');
END $$;
