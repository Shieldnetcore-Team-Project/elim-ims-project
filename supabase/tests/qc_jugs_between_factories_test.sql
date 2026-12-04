-- ============================================================================
-- Acceptance tests: QC moves empty jugs Kubwa <-> Lugbe; jug acceptors
-- (20261204220000_qc_jugs_between_factories_and_jug_acceptors.sql)
-- Users: 1/2 admins, 3 Lugbe Store, 4 Lugbe QC Liman, 5 Lugbe QC Joy (acceptor).
-- ============================================================================

INSERT INTO auth.users(id, email) VALUES
  ('a2200000-0000-0000-0000-000000000001', 'admin@qjf'),
  ('a2200000-0000-0000-0000-000000000002', 'admin2@qjf'),
  ('a2200000-0000-0000-0000-000000000003', 'store@qjf'),
  ('a2200000-0000-0000-0000-000000000004', 'liman@qjf'),
  ('a2200000-0000-0000-0000-000000000005', 'joy@qjf');
INSERT INTO profiles(id, email, full_name)
SELECT u.id, u.email, split_part(u.email, '@', 1) FROM auth.users u
 WHERE u.id::text LIKE 'a2200000-%' AND NOT EXISTS (SELECT 1 FROM profiles p WHERE p.id = u.id);
DELETE FROM user_roles WHERE user_id::text LIKE 'a2200000-%';
INSERT INTO user_roles(user_id, role) VALUES
  ('a2200000-0000-0000-0000-000000000001', 'super_admin'),
  ('a2200000-0000-0000-0000-000000000002', 'super_admin');
INSERT INTO user_roles(user_id, role, factory_id) VALUES
  ('a2200000-0000-0000-0000-000000000003', 'store_keeper', (SELECT id FROM factories WHERE code = 'lugbe')),
  ('a2200000-0000-0000-0000-000000000004', 'qc_officer', (SELECT id FROM factories WHERE code = 'lugbe')),
  ('a2200000-0000-0000-0000-000000000005', 'qc_officer', (SELECT id FROM factories WHERE code = 'lugbe'));
INSERT INTO qc_jug_acceptors(user_id, factory_id)
SELECT 'a2200000-0000-0000-0000-000000000005', id FROM factories WHERE code = 'lugbe';
INSERT INTO container_types(factory_id, name)
SELECT f.id, 'New Jug' FROM factories f WHERE f.code IN ('water', 'lugbe')
   AND NOT EXISTS (SELECT 1 FROM container_types ct WHERE ct.factory_id = f.id AND ct.name ~* 'jug' AND ct.name !~* 'old');
INSERT INTO raw_materials(id, factory_id, name, unit, current_stock, current_value, unit_cost)
SELECT x.id::uuid, f.id, x.n, 'Bottle', 1000, 1000, 1 FROM factories f,
  (VALUES ('c2200000-0000-0000-0000-000000000001', 'QJF Empty Dispenser Bottle (New)'),
          ('c2200000-0000-0000-0000-000000000002', 'QJF Cap')) AS x(id, n)
 WHERE f.code = 'lugbe';

CREATE OR REPLACE FUNCTION pg_temp.as_user(p text) RETURNS void LANGUAGE sql AS
  $$ SELECT set_config('test.uid', 'a2200000-0000-0000-0000-' || lpad(p, 12, '0'), false) $$;
CREATE OR REPLACE FUNCTION pg_temp.uid(p text) RETURNS uuid LANGUAGE sql AS
  $$ SELECT ('a2200000-0000-0000-0000-' || lpad(p, 12, '0'))::uuid $$;
CREATE OR REPLACE FUNCTION pg_temp.check(p_ok boolean, p_msg text) RETURNS void LANGUAGE plpgsql AS $$
BEGIN IF p_ok IS NOT TRUE THEN RAISE EXCEPTION 'ASSERTION FAILED: %', p_msg; END IF; END;
$$;
CREATE OR REPLACE FUNCTION pg_temp.err(p_sql text) RETURNS text LANGUAGE plpgsql AS $$
BEGIN EXECUTE p_sql; RETURN NULL; EXCEPTION WHEN OTHERS THEN RETURN SQLERRM; END;
$$;
CREATE OR REPLACE FUNCTION pg_temp.qc(p_code text) RETURNS numeric LANGUAGE sql AS $$
  SELECT COALESCE(SUM(CASE WHEN m.to_type = 'qc' THEN m.quantity ELSE -m.quantity END), 0)
    FROM container_movements m JOIN factories f ON f.id = m.factory_id
   WHERE f.code = p_code AND m.container_type_id = public._jug_type_for_kind(f.id, 'new')
     AND (m.to_type = 'qc' OR m.from_type = 'qc') $$;

-- @@ Test 1: Lugbe QC sends 15 empty jugs to Kubwa; Kubwa QC accepts them
DO $$
DECLARE
  l uuid := (SELECT id FROM factories WHERE code = 'lugbe');
  k uuid := (SELECT id FROM factories WHERE code = 'water');
  b jsonb; r jsonb; v_in qc_jug_batches%ROWTYPE;
  l0 numeric; k0 numeric;
BEGIN
  PERFORM pg_temp.as_user('1');
  b := public.send_jugs_to_qc(jsonb_build_object('factory_id', l, 'jug_kind', 'new', 'quantity', 20));
  PERFORM pg_temp.as_user('2');
  PERFORM public.accept_qc_jugs((b->>'id')::uuid, 20, NULL);
  l0 := pg_temp.qc('lugbe'); k0 := pg_temp.qc('water');

  PERFORM pg_temp.as_user('1');
  r := public.qc_post_jugs_to_pm(l, 1, 'Cracked', 15, NULL, NULL, 'factory');
  PERFORM pg_temp.check(r->>'reference' LIKE 'QFT-%' AND (r->>'good')::numeric = 15, 'posted ' || r::text);
  PERFORM pg_temp.check(pg_temp.qc('lugbe') = l0 - 16, 'left Lugbe QC (15 sent, 1 damaged): ' || pg_temp.qc('lugbe'));
  SELECT * INTO v_in FROM qc_jug_batches WHERE factory_id = k AND from_factory_id = l;
  PERFORM pg_temp.check(v_in.status = 'sent' AND v_in.quantity_sent = 15 AND v_in.jug_kind = 'new', 'waiting in Kubwa');
  PERFORM pg_temp.check(v_in.send_notes LIKE 'From % QC -- QFT-%', 'note ' || v_in.send_notes);
  PERFORM pg_temp.check(pg_temp.qc('water') = k0, 'nothing at Kubwa QC until accepted');
  PERFORM pg_temp.check(NOT EXISTS (SELECT 1 FROM qc_jug_batches WHERE factory_id = l AND pm_posting = r->>'reference'
                                      AND quantity_good > 0 AND status <> 'received'), 'Lugbe side closed');

  PERFORM pg_temp.as_user('2');
  PERFORM public.accept_qc_jugs(v_in.id, 15, NULL);
  PERFORM pg_temp.check(pg_temp.qc('water') = k0 + 15, 'Kubwa QC has them: ' || pg_temp.qc('water'));
  PERFORM pg_temp.check(EXISTS (SELECT 1 FROM container_movements WHERE factory_id = k AND source = 'factory_transfer'
                                  AND from_type = 'external' AND to_type = 'qc' AND quantity = 15), 'ledger in');

  PERFORM pg_temp.check(pg_temp.err(format('SELECT public.qc_post_jugs_to_pm(%L, 0, NULL, 1, NULL, NULL, %L)',
                          (SELECT id FROM factories WHERE code NOT IN ('water', 'lugbe') LIMIT 1), 'factory')) IS NOT NULL,
                        'not from another factory');
END $$;

-- Store issues: 10 jugs and 5 caps to Liman; 4 jugs to QC with no name.
DO $$
BEGIN
  PERFORM pg_temp.as_user('3');
  PERFORM public.issue_raw_material(jsonb_build_object('material_id', 'c2200000-0000-0000-0000-000000000001', 'quantity', 10,
    'purpose', 'general', 'issued_to_department', 'quality_control', 'issued_to_user', pg_temp.uid('4'), 'reason', 'QC'));
  PERFORM public.issue_raw_material(jsonb_build_object('material_id', 'c2200000-0000-0000-0000-000000000002', 'quantity', 5,
    'purpose', 'general', 'issued_to_department', 'quality_control', 'issued_to_user', pg_temp.uid('4'), 'reason', 'QC'));
  PERFORM public.issue_raw_material(jsonb_build_object('material_id', 'c2200000-0000-0000-0000-000000000001', 'quantity', 4,
    'purpose', 'general', 'issued_to_department', 'quality_control', 'reason', 'QC'));
END $$;

-- @@ Test 2: Joy accepts Liman's jugs (not his caps); the jugs become her stock
SET ROLE authenticated;
DO $$
DECLARE e text; v jsonb; rid uuid; cid uuid;
BEGIN
  PERFORM pg_temp.as_user('5');
  PERFORM pg_temp.check((SELECT count(*) FROM qc_store_receipts WHERE issued_to_user = pg_temp.uid('5') AND quantity = 4) = 1,
                        'unnamed jug issue is in Joy''s name');
  PERFORM public.qc_confirm_store_receipt((SELECT id FROM qc_store_receipts WHERE issued_to_user = pg_temp.uid('5') AND quantity = 4));
  PERFORM pg_temp.check((SELECT count(*) FROM qc_store_receipts WHERE issued_to_user = pg_temp.uid('4')) = 1,
                        'Joy sees the pending jug issue only');
  rid := (SELECT id FROM qc_store_receipts WHERE issued_to_user = pg_temp.uid('4'));
  PERFORM public.qc_confirm_store_receipt(rid);
  PERFORM pg_temp.check((SELECT count(*) FROM qc_store_receipts WHERE id = rid) = 1, 'Joy still sees what she accepted');

  PERFORM pg_temp.as_user('4');
  PERFORM pg_temp.check(NOT EXISTS (SELECT 1 FROM qc_store_receipts WHERE id = rid), 'gone from Liman''s list');
  cid := (SELECT id FROM qc_store_receipts WHERE issued_to_user = pg_temp.uid('4'));
  PERFORM pg_temp.check(cid IS NOT NULL, 'Liman still has his caps');
  e := pg_temp.err($q$SELECT public.qc_record_store_usage('{"material_id":"c2200000-0000-0000-0000-000000000001","quantity":1,"reason":"x"}')$q$);
  PERFORM pg_temp.check(e LIKE '%Only 0%', 'Liman holds none of the jugs: ' || COALESCE(e, 'no error'));

  PERFORM pg_temp.as_user('5');
  e := pg_temp.err(format('SELECT public.qc_confirm_store_receipt(%L)', cid));
  PERFORM pg_temp.check(e IS NOT NULL, 'Joy cannot confirm Liman''s caps');
  e := pg_temp.err($q$SELECT public.qc_record_store_usage('{"material_id":"c2200000-0000-0000-0000-000000000001","quantity":15,"reason":"x"}')$q$);
  PERFORM pg_temp.check(e LIKE '%Only 14%', 'Joy holds 14: ' || COALESCE(e, 'no error'));
  v := public.qc_record_store_usage('{"material_id":"c2200000-0000-0000-0000-000000000001","quantity":14,"reason":"x"}');
  PERFORM pg_temp.check((v->>'available')::numeric = 0, 'used ' || v::text);
END $$;
RESET ROLE;
