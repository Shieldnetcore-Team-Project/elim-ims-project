-- Acceptance test: 20261203170000 -- Finance 'post' on the account counts as Accounts.
INSERT INTO auth.users(id, email) VALUES ('a9d40000-0000-0000-0000-000000000009', 'admin@ra');
INSERT INTO user_roles(user_id, role) VALUES ('a9d40000-0000-0000-0000-000000000009', 'super_admin') ON CONFLICT DO NOTHING;
INSERT INTO auth.users(id, email) VALUES ('a9d40000-0000-0000-0000-000000000001', 'marry@ra'),
                                         ('a9d40000-0000-0000-0000-000000000002', 'other@ra');
INSERT INTO permission_overrides(user_id, module, action, granted) VALUES
  ('a9d40000-0000-0000-0000-000000000001', 'finance', 'post', true),
  ('a9d40000-0000-0000-0000-000000000002', 'finance', 'view', true);

CREATE OR REPLACE FUNCTION pg_temp.check(p_ok boolean, p_msg text) RETURNS void LANGUAGE plpgsql AS $$
BEGIN IF p_ok IS NOT TRUE THEN RAISE EXCEPTION 'ASSERTION FAILED: %', p_msg; END IF; END;
$$;

-- @@ Test 1: finance post on the account = Accounts; finance view alone is not
DO $$
BEGIN
  PERFORM pg_temp.check(public.is_requisition_accounts('a9d40000-0000-0000-0000-000000000001'), 'finance post counts');
  PERFORM pg_temp.check(NOT public.is_requisition_accounts('a9d40000-0000-0000-0000-000000000002'), 'finance view does not');
END $$;
