-- Acceptance test: 20261207110000 -- each factory's maintenance is its own.
INSERT INTO factories(id, code, name) VALUES
  ('f9e80000-0000-0000-0000-000000000001', 'mpfk', 'MPF K'), ('f9e80000-0000-0000-0000-000000000002', 'mpfl', 'MPF L');
INSERT INTO auth.users(id, email) VALUES
  ('a9e80000-0000-0000-0000-000000000001', 'admin@mpf'), ('a9e80000-0000-0000-0000-000000000002', 'k@mpf'),
  ('a9e80000-0000-0000-0000-000000000003', 'l@mpf');
DELETE FROM user_roles WHERE user_id::text LIKE 'a9e80000%';
-- Roles with no factory on them, as older accounts have: the home factory decides.
INSERT INTO user_roles(user_id, role) VALUES
  ('a9e80000-0000-0000-0000-000000000001', 'super_admin'),
  ('a9e80000-0000-0000-0000-000000000002', 'maintenance'), ('a9e80000-0000-0000-0000-000000000003', 'maintenance');
INSERT INTO profiles(id, email) SELECT id, email FROM auth.users WHERE id::text LIKE 'a9e80000%' ON CONFLICT DO NOTHING;
UPDATE profiles SET active_factory_id = 'f9e80000-0000-0000-0000-000000000001' WHERE id IN ('a9e80000-0000-0000-0000-000000000001', 'a9e80000-0000-0000-0000-000000000002');
UPDATE profiles SET active_factory_id = 'f9e80000-0000-0000-0000-000000000002' WHERE id = 'a9e80000-0000-0000-0000-000000000003';
SELECT set_config('test.uid', '', false);
INSERT INTO vehicles(factory_id, plate_number) VALUES
  ('f9e80000-0000-0000-0000-000000000001', 'MPF-K'), ('f9e80000-0000-0000-0000-000000000002', 'MPF-L');
INSERT INTO maintenance_requests(factory_id, request_number, category, title) VALUES
  ('f9e80000-0000-0000-0000-000000000001', 'MPF-RK', 'other', 'K job'), ('f9e80000-0000-0000-0000-000000000002', 'MPF-RL', 'other', 'L job');

CREATE OR REPLACE FUNCTION pg_temp.check(p_ok boolean, p_msg text) RETURNS void LANGUAGE plpgsql AS $$
BEGIN IF p_ok IS NOT TRUE THEN RAISE EXCEPTION 'ASSERTION FAILED: %', p_msg; END IF; END;
$$;
CREATE OR REPLACE FUNCTION pg_temp.seen() RETURNS text LANGUAGE sql AS $$
  SELECT (SELECT string_agg(plate_number, ',' ORDER BY plate_number) FROM vehicles WHERE plate_number LIKE 'MPF-%') || '|' ||
         (SELECT string_agg(request_number, ',' ORDER BY request_number) FROM maintenance_requests WHERE request_number LIKE 'MPF-%');
$$;

-- @@ Test 1: each maintenance officer sees only their own factory; the Admin sees both
SET ROLE authenticated;
DO $$
BEGIN
  PERFORM set_config('test.uid', 'a9e80000-0000-0000-0000-000000000002', false);
  PERFORM pg_temp.check(pg_temp.seen() = 'MPF-K|MPF-RK', 'K sees ' || pg_temp.seen());
  PERFORM set_config('test.uid', 'a9e80000-0000-0000-0000-000000000003', false);
  PERFORM pg_temp.check(pg_temp.seen() = 'MPF-L|MPF-RL', 'L sees ' || pg_temp.seen());
  PERFORM set_config('test.uid', 'a9e80000-0000-0000-0000-000000000001', false);
  PERFORM pg_temp.check(pg_temp.seen() = 'MPF-K,MPF-L|MPF-RK,MPF-RL', 'Admin sees ' || pg_temp.seen());
END $$;
RESET ROLE;

-- @@ Test 2: posting and the sheets are refused in the other factory, allowed in one's own
DO $$
DECLARE k uuid := 'f9e80000-0000-0000-0000-000000000001'; l uuid := 'f9e80000-0000-0000-0000-000000000002'; q text; m text; n int := 0;
BEGIN
  PERFORM set_config('test.uid', 'a9e80000-0000-0000-0000-000000000002', false);
  FOREACH q IN ARRAY ARRAY[
    'SELECT public.save_maintenance_part(jsonb_build_object(''factory_id'', $1, ''name'', ''MPF belt'', ''unit'', ''Piece''))::text',
    'SELECT public.maintenance_stock_sheet($1, ''2026-12-01'', ''2026-12-31'')::text',
    'SELECT count(*)::text FROM public.maintenance_parts_sheet($1, ''2026-12-01'', ''2026-12-31'')',
    'SELECT public.maintenance_petrol_ledger($1, ''2026-12-01'', ''2026-12-31'')::text'] LOOP
    EXECUTE q INTO m USING k;
    BEGIN EXECUTE q INTO m USING l; m := 'allowed';
    EXCEPTION WHEN others THEN m := SQLERRM; END;
    PERFORM pg_temp.check(m LIKE '%another factory%', q || ' -> ' || m);
    n := n + 1;
  END LOOP;
  PERFORM pg_temp.check(n = 4, 'all tried');
  BEGIN PERFORM public.maintenance_receive_stock(jsonb_build_object('factory_id', l, 'quantity', 1)); m := 'allowed';
  EXCEPTION WHEN others THEN m := SQLERRM; END;
  PERFORM pg_temp.check(m LIKE '%another factory%', 'receive -> ' || m);
  PERFORM pg_temp.check(pg_get_functiondef('public.maintenance_remove_receipt(uuid)'::regprocedure) LIKE '%_assert_my_factory(v.factory_id)%', 'remove checked');
END $$;

-- @@ Test 3: audit entries of the other factory's maintenance are hidden; other entries are not affected
DO $$
BEGIN
  PERFORM set_config('test.uid', '', false);
  INSERT INTO audit_logs(factory_id, action, entity, entity_id) VALUES
    ('f9e80000-0000-0000-0000-000000000001', 'create', 'maintenance_logs', 'mpf-1'),
    ('f9e80000-0000-0000-0000-000000000002', 'create', 'maintenance_logs', 'mpf-2'),
    ('f9e80000-0000-0000-0000-000000000002', 'create', 'vehicles', 'mpf-3'),
    ('f9e80000-0000-0000-0000-000000000002', 'create', 'sales', 'mpf-4');
  INSERT INTO user_roles(user_id, role) VALUES ('a9e80000-0000-0000-0000-000000000002', 'auditor') ON CONFLICT DO NOTHING;
END $$;
SET ROLE authenticated;
DO $$
DECLARE v text;
BEGIN
  PERFORM set_config('test.uid', 'a9e80000-0000-0000-0000-000000000002', false);
  SELECT string_agg(entity_id, ',' ORDER BY entity_id) INTO v FROM audit_logs WHERE entity_id LIKE 'mpf-%';
  PERFORM pg_temp.check(v = 'mpf-1,mpf-4', 'K auditor sees ' || COALESCE(v, 'none'));
END $$;
RESET ROLE;
