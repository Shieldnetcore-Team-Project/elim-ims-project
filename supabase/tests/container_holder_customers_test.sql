-- Acceptance test: 20261203210000 container_holder_customers.
INSERT INTO factories(id, code, name) VALUES ('f9d70000-0000-0000-0000-000000000001', 'chcfac', 'CHC Factory');
INSERT INTO auth.users(id, email) VALUES ('a9d70000-0000-0000-0000-000000000001', 'admin@chc');
INSERT INTO user_roles(user_id, role) VALUES ('a9d70000-0000-0000-0000-000000000001', 'super_admin') ON CONFLICT DO NOTHING;
INSERT INTO customers(factory_id, name, registered) VALUES
  ('f9d70000-0000-0000-0000-000000000001', 'CHC Office Delivery', true),
  ('f9d70000-0000-0000-0000-000000000001', 'CHC Walk', false);
SELECT set_config('test.uid', 'a9d70000-0000-0000-0000-000000000001', false);
CREATE OR REPLACE FUNCTION pg_temp.check(p_ok boolean, p_msg text) RETURNS void LANGUAGE plpgsql AS $$
BEGIN IF p_ok IS NOT TRUE THEN RAISE EXCEPTION 'ASSERTION FAILED: %', p_msg; END IF; END;
$$;
-- @@ Test 1: the distributor comes back marked registered
DO $$
BEGIN
  PERFORM pg_temp.check((SELECT registered FROM public.container_holder_customers('f9d70000-0000-0000-0000-000000000001')
                          WHERE name = 'CHC Office Delivery'), 'distributor listed');
  PERFORM pg_temp.check((SELECT count(*) FROM public.container_holder_customers('f9d70000-0000-0000-0000-000000000001')) = 2, 'both listed');
END $$;
