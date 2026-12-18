-- ============================================================================
-- Lugbe QC blows jug preforms, stocks the new jugs and issues them to the Store
-- (20261218100000). Users: 1 admin, 3 Lugbe Store, 4 Lugbe QC.
-- ============================================================================
INSERT INTO auth.users(id, email) VALUES
  ('a3300000-0000-0000-0000-000000000001', 'admin@qbj'),
  ('a3300000-0000-0000-0000-000000000003', 'store@qbj'),
  ('a3300000-0000-0000-0000-000000000004', 'qc@qbj');
INSERT INTO profiles(id, email, full_name)
SELECT u.id, u.email, split_part(u.email, '@', 1) FROM auth.users u
 WHERE u.id::text LIKE 'a3300000-%' AND NOT EXISTS (SELECT 1 FROM profiles p WHERE p.id = u.id);
DELETE FROM user_roles WHERE user_id::text LIKE 'a3300000-%';
INSERT INTO user_roles(user_id, role) VALUES ('a3300000-0000-0000-0000-000000000001', 'super_admin');
INSERT INTO user_roles(user_id, role, factory_id) VALUES
  ('a3300000-0000-0000-0000-000000000003', 'store_keeper', (SELECT id FROM factories WHERE code = 'lugbe')),
  ('a3300000-0000-0000-0000-000000000004', 'qc_officer', (SELECT id FROM factories WHERE code = 'lugbe'));
INSERT INTO raw_materials(id, factory_id, name, unit, current_stock, current_value, unit_cost, is_preform)
SELECT x.id::uuid, f.id, x.n, 'Piece', x.s, x.s, 1, x.p FROM factories f,
  (VALUES ('c3300000-0000-0000-0000-000000000001', 'QBJ JUG PREFORM', 500, true),
          ('c3300000-0000-0000-0000-000000000002', 'QBJ New Jug', 10, false)) AS x(id, n, s, p)
 WHERE f.code = 'lugbe';
INSERT INTO preform_holdings(factory_id, operator_id, material_id, quantity)
SELECT f.id, 'a3300000-0000-0000-0000-000000000004', 'c3300000-0000-0000-0000-000000000001', 100
  FROM factories f WHERE f.code = 'lugbe';

CREATE OR REPLACE FUNCTION pg_temp.as_user(p text) RETURNS void LANGUAGE sql AS
  $$ SELECT set_config('test.uid', 'a3300000-0000-0000-0000-' || lpad(p, 12, '0'), false) $$;
CREATE OR REPLACE FUNCTION pg_temp.check(p_ok boolean, p_msg text) RETURNS void LANGUAGE plpgsql AS $$
BEGIN IF p_ok IS NOT TRUE THEN RAISE EXCEPTION 'ASSERTION FAILED: %', p_msg; END IF; END;
$$;
CREATE OR REPLACE FUNCTION pg_temp.err(p_sql text) RETURNS text LANGUAGE plpgsql AS $$
BEGIN EXECUTE p_sql; RETURN NULL; EXCEPTION WHEN OTHERS THEN RETURN SQLERRM; END;
$$;
CREATE OR REPLACE FUNCTION pg_temp.bal() RETURNS numeric LANGUAGE sql AS
  $$ SELECT public._qc_new_jug_balance('c3300000-0000-0000-0000-000000000002') $$;

-- @@ QC blows, stocks, issues; the Store accepts
DO $$
DECLARE
  l uuid := (SELECT id FROM factories WHERE code = 'lugbe');
  m uuid := 'c3300000-0000-0000-0000-000000000002';
  r jsonb; i jsonb; v_rec uuid;
BEGIN
  PERFORM pg_temp.as_user('4');
  r := public.save_preform_shift(jsonb_build_object('material_id', 'c3300000-0000-0000-0000-000000000001',
         'production_date', public._pf_today(), 'shift', 'day', 'good_bottles', 40, 'damaged_bottles', 2,
         'client_ref', gen_random_uuid()));
  v_rec := (r->>'id')::uuid;
  PERFORM public.set_shift_jug(v_rec, m);
  r := public.submit_preform_shift(v_rec);
  PERFORM pg_temp.check(r->>'status' = 'completed' AND (r->>'stocked')::numeric = 40, 'submit ' || r::text);
  PERFORM pg_temp.check(pg_temp.bal() = 40, 'blown jugs in QC stock: ' || pg_temp.bal());
  PERFORM pg_temp.check((SELECT quantity FROM preform_holdings WHERE material_id = 'c3300000-0000-0000-0000-000000000001') = 58, 'preforms used');

  PERFORM public.qc_stock_new_jugs(jsonb_build_object('factory_id', l, 'material_id', m, 'quantity', 5));
  PERFORM pg_temp.check(pg_temp.bal() = 45, 'stocked by hand');
  PERFORM pg_temp.check(pg_temp.err(format('SELECT public.qc_issue_new_jugs_to_store(%L::jsonb)',
    jsonb_build_object('factory_id', l, 'material_id', m, 'quantity', 46))) LIKE '%cannot issue%', 'over-issue refused');
  i := public.qc_issue_new_jugs_to_store(jsonb_build_object('factory_id', l, 'material_id', m, 'quantity', 30));
  PERFORM pg_temp.check(pg_temp.bal() = 15, 'waiting issue leaves stock');
  PERFORM pg_temp.check((SELECT balance FROM public.qc_new_jug_stock(l) WHERE id = m) = 15, 'stock list');

  PERFORM pg_temp.as_user('3');
  PERFORM public.accept_qc_jug_issue((i->>'id')::uuid);
  PERFORM pg_temp.check((SELECT current_stock FROM raw_materials WHERE id = m) = 40, 'Store stock up');

  PERFORM pg_temp.as_user('1');
  PERFORM pg_temp.check(pg_temp.err(format('SELECT public.reverse_preform_shift(%L, %L)', v_rec, 'mistake'))
    LIKE '%issued to the Store%', 'reversal refused once issued');
END $$;

-- @@ QC enters its opening stock of jug preforms (20261218110000)
DO $$
DECLARE
  l uuid := (SELECT id FROM factories WHERE code = 'lugbe');
  p uuid := 'c3300000-0000-0000-0000-000000000001';
  before numeric; r jsonb; v_from date := date_trunc('month', public._pf_today())::date;
BEGIN
  PERFORM pg_temp.as_user('4');
  SELECT quantity INTO before FROM preform_holdings WHERE material_id = p;
  r := public.qc_set_jug_preform_opening(jsonb_build_object('factory_id', l, 'material_id', p, 'quantity', 3000));
  PERFORM pg_temp.check((r->>'held')::numeric = before + 3000, 'opening added ' || r::text);
  r := public.qc_set_jug_preform_opening(jsonb_build_object('factory_id', l, 'material_id', p, 'quantity', 2954));
  PERFORM pg_temp.check((r->>'held')::numeric = before + 2954, 'entering again replaces ' || r::text);
  PERFORM pg_temp.check((SELECT opening FROM public.preform_daily_report(l, v_from, public._pf_today()) WHERE material_id = p AND day = v_from) = 2954,
    'shows as Opening this month');
  PERFORM pg_temp.check((SELECT current_stock FROM raw_materials WHERE id = p) = 500, 'Store stock untouched');
  PERFORM pg_temp.as_user('3');
  PERFORM pg_temp.check(pg_temp.err(format('SELECT public.qc_set_jug_preform_opening(%L::jsonb)',
    jsonb_build_object('factory_id', l, 'material_id', p, 'quantity', 1))) LIKE '%Only Quality Control%', 'Store refused');
END $$;
