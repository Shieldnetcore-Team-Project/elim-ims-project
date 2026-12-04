-- ============================================================================
-- Acceptance tests: each person sees only the Store issues named to them
-- (20261204200000_issue_isolation.sql).
-- Users: 1 Store, 2 QC Joy, 3 QC Ada, 4 PM Odun, 5 PM Bola, 6 admin.
-- ============================================================================

INSERT INTO factories(id, code, name) VALUES ('f1500000-0000-0000-0000-000000000001', 'isofac', 'Iso Factory');
INSERT INTO auth.users(id, email) VALUES
  ('a1500000-0000-0000-0000-000000000001', 'store@iso'),
  ('a1500000-0000-0000-0000-000000000002', 'joy@iso'),
  ('a1500000-0000-0000-0000-000000000003', 'ada@iso'),
  ('a1500000-0000-0000-0000-000000000004', 'odun@iso'),
  ('a1500000-0000-0000-0000-000000000005', 'bola@iso'),
  ('a1500000-0000-0000-0000-000000000006', 'admin@iso');
INSERT INTO profiles(id, email, full_name)
SELECT u.id, u.email, split_part(u.email, '@', 1) FROM auth.users u
 WHERE u.id::text LIKE 'a1500000-%' AND NOT EXISTS (SELECT 1 FROM profiles p WHERE p.id = u.id);
DELETE FROM user_roles WHERE user_id::text LIKE 'a1500000-%';
INSERT INTO user_roles(user_id, role, factory_id) VALUES
  ('a1500000-0000-0000-0000-000000000001', 'store_keeper', 'f1500000-0000-0000-0000-000000000001'),
  ('a1500000-0000-0000-0000-000000000002', 'qc_officer', 'f1500000-0000-0000-0000-000000000001'),
  ('a1500000-0000-0000-0000-000000000003', 'qc_officer', 'f1500000-0000-0000-0000-000000000001'),
  ('a1500000-0000-0000-0000-000000000004', 'production', 'f1500000-0000-0000-0000-000000000001'),
  ('a1500000-0000-0000-0000-000000000005', 'production', 'f1500000-0000-0000-0000-000000000001');
INSERT INTO user_roles(user_id, role) VALUES ('a1500000-0000-0000-0000-000000000006', 'super_admin');
INSERT INTO raw_materials(id, factory_id, name, unit, current_stock, current_value, unit_cost) VALUES
  ('c1500000-0000-0000-0000-000000000001', 'f1500000-0000-0000-0000-000000000001', 'ISO Cap', 'Piece', 100000, 100000, 1),
  ('c1500000-0000-0000-0000-000000000002', 'f1500000-0000-0000-0000-000000000001', 'ISO Label', 'Piece', 100000, 100000, 1);

CREATE OR REPLACE FUNCTION pg_temp.as_user(p text) RETURNS void LANGUAGE sql AS
  $$ SELECT set_config('test.uid', 'a1500000-0000-0000-0000-' || lpad(p, 12, '0'), false) $$;
CREATE OR REPLACE FUNCTION pg_temp.uid(p text) RETURNS uuid LANGUAGE sql AS
  $$ SELECT ('a1500000-0000-0000-0000-' || lpad(p, 12, '0'))::uuid $$;
CREATE OR REPLACE FUNCTION pg_temp.check(p_ok boolean, p_msg text) RETURNS void LANGUAGE plpgsql AS $$
BEGIN IF p_ok IS NOT TRUE THEN RAISE EXCEPTION 'ASSERTION FAILED: %', p_msg; END IF; END;
$$;
CREATE OR REPLACE FUNCTION pg_temp.err(p_sql text) RETURNS text LANGUAGE plpgsql AS $$
BEGIN EXECUTE p_sql; RETURN NULL; EXCEPTION WHEN OTHERS THEN RETURN SQLERRM; END;
$$;

-- Store issues: Cap 100 to Joy, 50 to Ada (QC); Cap 1000 to Odun, Label 300 to Bola,
-- Cap 7 to Production with no name.
DO $$
BEGIN
  PERFORM pg_temp.as_user('1');
  PERFORM public.issue_raw_material(jsonb_build_object('material_id', 'c1500000-0000-0000-0000-000000000001', 'quantity', 100,
    'purpose', 'general', 'issued_to_department', 'quality_control', 'issued_to_user', pg_temp.uid('2'), 'reason', 'QC'));
  PERFORM public.issue_raw_material(jsonb_build_object('material_id', 'c1500000-0000-0000-0000-000000000001', 'quantity', 50,
    'purpose', 'general', 'issued_to_department', 'quality_control', 'issued_to_user', pg_temp.uid('3'), 'reason', 'QC'));
  PERFORM public.issue_raw_material(jsonb_build_object('material_id', 'c1500000-0000-0000-0000-000000000001', 'quantity', 1000,
    'purpose', 'production', 'issued_to_department', 'production', 'issued_to_user', pg_temp.uid('4')));
  PERFORM public.issue_raw_material(jsonb_build_object('material_id', 'c1500000-0000-0000-0000-000000000002', 'quantity', 300,
    'purpose', 'production', 'issued_to_department', 'production', 'issued_to_user', pg_temp.uid('5')));
  PERFORM public.issue_raw_material(jsonb_build_object('material_id', 'c1500000-0000-0000-0000-000000000001', 'quantity', 7,
    'purpose', 'production', 'issued_to_department', 'production'));
END $$;

-- @@ Test 1: QC sees only her own receipts; only she confirms; uses only her stock
SET ROLE authenticated;
DO $$
DECLARE e text; v jsonb; rid uuid;
BEGIN
  PERFORM pg_temp.as_user('2');
  PERFORM pg_temp.check((SELECT COUNT(*) FROM qc_store_receipts WHERE factory_id = 'f1500000-0000-0000-0000-000000000001') = 1,
                        'Joy sees one receipt');
  PERFORM pg_temp.as_user('1');
  PERFORM pg_temp.check((SELECT COUNT(*) FROM qc_store_receipts WHERE factory_id = 'f1500000-0000-0000-0000-000000000001') = 2,
                        'the Store sees both');
  PERFORM pg_temp.as_user('6');
  SELECT id INTO rid FROM qc_store_receipts WHERE issued_to_user = pg_temp.uid('3');
  PERFORM pg_temp.as_user('2');
  e := pg_temp.err(format('SELECT public.qc_confirm_store_receipt(%L)', rid));
  PERFORM pg_temp.check(e IS NOT NULL, 'Joy cannot confirm Ada''s receipt');
  PERFORM pg_temp.as_user('3');
  PERFORM public.qc_confirm_store_receipt(rid);
  PERFORM pg_temp.as_user('2');
  PERFORM public.qc_confirm_store_receipt((SELECT id FROM qc_store_receipts WHERE issued_to_user = pg_temp.uid('2')));
  e := pg_temp.err($q$SELECT public.qc_record_store_usage('{"material_id":"c1500000-0000-0000-0000-000000000001","quantity":101,"reason":"x"}')$q$);
  PERFORM pg_temp.check(e LIKE '%Only 100%', 'Joy has 100, not 150: ' || COALESCE(e, 'no error'));
  v := public.qc_record_store_usage('{"material_id":"c1500000-0000-0000-0000-000000000001","quantity":100,"reason":"x"}');
  PERFORM pg_temp.as_user('3');
  PERFORM pg_temp.check((SELECT COUNT(*) FROM qc_store_usage WHERE factory_id = 'f1500000-0000-0000-0000-000000000001') = 0,
                        'Ada does not see Joy''s usage');
  v := public.qc_record_store_usage('{"material_id":"c1500000-0000-0000-0000-000000000001","quantity":50,"reason":"y"}');
  PERFORM pg_temp.check((v->>'available')::numeric = 0, 'Ada used her 50: ' || v::text);
END $$;
RESET ROLE;

-- @@ Test 2: Production's Store issues and Process Material options per PM
DO $$
DECLARE f uuid := 'f1500000-0000-0000-0000-000000000001';
BEGIN
  PERFORM pg_temp.as_user('4');
  PERFORM pg_temp.check((SELECT COUNT(*) FROM public.production_store_issues(f, CURRENT_DATE - 1, CURRENT_DATE + 1)) = 2,
                        'Odun: his 1000 + the unnamed 7');
  PERFORM pg_temp.check(NOT EXISTS (SELECT 1 FROM public.production_material_options(f) WHERE material_name = 'ISO Label'),
                        'Odun does not get Bola''s label');
  PERFORM pg_temp.check((SELECT received_since FROM public.production_material_options(f) WHERE material_name = 'ISO Cap') = 1007,
                        'Odun Qty In = 1007');
  PERFORM pg_temp.as_user('5');
  PERFORM pg_temp.check((SELECT COUNT(*) FROM public.production_store_issues(f, CURRENT_DATE - 1, CURRENT_DATE + 1)) = 2,
                        'Bola: her label + the unnamed 7');
  PERFORM pg_temp.check((SELECT received_since FROM public.production_material_options(f) WHERE material_name = 'ISO Cap') = 7,
                        'Bola Cap Qty In = 7 (unnamed only)');
  PERFORM pg_temp.check((SELECT received_since FROM public.production_material_options(f) WHERE material_name = 'ISO Label') = 300,
                        'Bola Label Qty In = 300');
  PERFORM pg_temp.as_user('1');
  PERFORM pg_temp.check((SELECT COUNT(*) FROM public.production_store_issues(f, CURRENT_DATE - 1, CURRENT_DATE + 1)) = 3,
                        'the Store sees all three');
END $$;

-- @@ Test 3: from the cutover each PM's Process Material lines chain and show on their own
-- (reports can't be future-dated: the cutover moves to 5 days ago for the test)
DO $$ BEGIN
  EXECUTE format('CREATE OR REPLACE FUNCTION public._pm_isolation_from() RETURNS date LANGUAGE sql IMMUTABLE AS $f$ SELECT %L::date $f$',
                 CURRENT_DATE - 5);
END $$;
DO $$
DECLARE f uuid := 'f1500000-0000-0000-0000-000000000001'; m uuid := 'c1500000-0000-0000-0000-000000000001';
  o1 uuid; o2 uuid; b1 uuid; e text;
BEGIN
  -- shared line before the cutover
  PERFORM pg_temp.as_user('4');
  PERFORM public.save_production_material_report(jsonb_build_object('factory_id', f, 'report_date', CURRENT_DATE - 6,
    'lines', jsonb_build_array(jsonb_build_object('material_id', m, 'opening', 0, 'qty_in', 500, 'qty_used', 100))));
  -- Odun 5 Dec (opens 400), Bola 5 Dec (opens 400 too), Odun 6 Dec
  PERFORM public.save_production_material_report(jsonb_build_object('factory_id', f, 'report_date', CURRENT_DATE - 5,
    'lines', jsonb_build_array(jsonb_build_object('material_id', m, 'opening', 400, 'qty_in', 0, 'qty_used', 50))));
  PERFORM public.save_production_material_report(jsonb_build_object('factory_id', f, 'report_date', CURRENT_DATE - 4,
    'lines', jsonb_build_array(jsonb_build_object('material_id', m, 'opening', 350, 'qty_in', 0, 'qty_used', 10))));
  PERFORM pg_temp.as_user('5');
  PERFORM pg_temp.check((SELECT last_balance FROM public.production_material_options(f) WHERE material_id = m) = 400,
                        'Bola starts at the shared 400, not Odun''s 340');
  PERFORM public.save_production_material_report(jsonb_build_object('factory_id', f, 'report_date', CURRENT_DATE - 5,
    'lines', jsonb_build_array(jsonb_build_object('material_id', m, 'opening', 400, 'qty_in', 0, 'qty_used', 200))));
  SELECT id INTO o1 FROM production_material_reports WHERE material_id = m AND report_date = CURRENT_DATE - 5 AND created_by = pg_temp.uid('4');
  SELECT id INTO o2 FROM production_material_reports WHERE material_id = m AND report_date = CURRENT_DATE - 4;
  SELECT id INTO b1 FROM production_material_reports WHERE material_id = m AND report_date = CURRENT_DATE - 5 AND created_by = pg_temp.uid('5');
  PERFORM pg_temp.check((SELECT opening FROM production_material_reports WHERE id = o2) = 350,
                        'Bola''s line did not re-chain Odun''s 6 Dec');
  -- Odun edits his 5 Dec: his 6 Dec follows, Bola's does not
  PERFORM pg_temp.as_user('4');
  PERFORM public.save_production_material_report(jsonb_build_object('id', o1, 'qty_used', 20));
  PERFORM pg_temp.check((SELECT opening FROM production_material_reports WHERE id = o2) = 380, 'Odun 6 Dec opens 380');
  PERFORM pg_temp.check((SELECT opening FROM production_material_reports WHERE id = b1) = 400, 'Bola untouched');
  PERFORM pg_temp.check((SELECT last_balance FROM public.production_material_options(f) WHERE material_id = m) = 370,
                        'Odun''s own last balance 370');
  e := pg_temp.err(format('SELECT public.save_production_material_report(jsonb_build_object(''id'', %L::uuid, ''qty_used'', 1))', b1));
  PERFORM pg_temp.check(e LIKE '%only they change it%', 'Odun cannot edit Bola''s line: ' || COALESCE(e, 'no error'));
END $$;

-- @@ Test 4: Process Material lines are read per PM (RLS); Admin sees all
SET ROLE authenticated;
DO $$
DECLARE m uuid := 'c1500000-0000-0000-0000-000000000001';
BEGIN
  PERFORM pg_temp.as_user('5');
  PERFORM pg_temp.check((SELECT COUNT(*) FROM production_material_reports WHERE material_id = m) = 2,
                        'Bola: the shared 4 Dec + her 5 Dec');
  PERFORM pg_temp.as_user('4');
  PERFORM pg_temp.check((SELECT COUNT(*) FROM production_material_reports WHERE material_id = m) = 3,
                        'Odun: the shared 4 Dec + his two');
  PERFORM pg_temp.as_user('6');
  PERFORM pg_temp.check((SELECT COUNT(*) FROM production_material_reports WHERE material_id = m) = 4, 'Admin: all four');
END $$;
RESET ROLE;
