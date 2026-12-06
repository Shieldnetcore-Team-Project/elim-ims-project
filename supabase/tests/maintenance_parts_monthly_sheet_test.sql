-- ============================================================================
-- Acceptance tests: spare parts monthly sheet (20261206120000)
-- ============================================================================

INSERT INTO factories(id, code, name) VALUES ('fa000000-0000-0000-0000-0000000000b1', 'mparts', 'Parts Test Factory');
INSERT INTO auth.users(id, email) VALUES ('a0000000-0000-0000-0000-0000000000b1', 'admin@mparts');
INSERT INTO user_roles(user_id, role, factory_id) VALUES
  ('a0000000-0000-0000-0000-0000000000b1', 'super_admin', NULL) ON CONFLICT DO NOTHING;

CREATE OR REPLACE FUNCTION pg_temp.check(p_ok boolean, p_msg text) RETURNS void LANGUAGE plpgsql AS $$
BEGIN IF p_ok IS NOT TRUE THEN RAISE EXCEPTION 'ASSERTION FAILED: %', p_msg; END IF; END;
$$;

-- @@ Test 1: a row that does not tally refuses the whole sheet
DO $$
DECLARE ok boolean := false;
BEGIN
  PERFORM set_config('test.uid', 'a0000000-0000-0000-0000-0000000000b1', false);
  BEGIN
    PERFORM * FROM public.import_maintenance_parts_sheet('fa000000-0000-0000-0000-0000000000b1', '2026-11-01',
      '[{"description":"Vertical rubber","opening":86,"new_stock":0,"total_stock":86,"qty_out":2,"received_by":"Mike","closing":84},
        {"description":"Blowing rubber","opening":19,"new_stock":0,"total_stock":19,"qty_out":7,"closing":13}]'::jsonb);
  EXCEPTION WHEN OTHERS THEN ok := SQLERRM LIKE 'Nothing loaded%Blowing rubber%';
  END;
  PERFORM pg_temp.check(ok, 'untallied row refuses all');
  PERFORM pg_temp.check(NOT EXISTS (SELECT 1 FROM maintenance_parts WHERE factory_id = 'fa000000-0000-0000-0000-0000000000b1'), 'nothing added');
END $$;

-- @@ Test 2: load, report November, skip on second run
DO $$
DECLARE n int; r record;
BEGIN
  PERFORM set_config('test.uid', 'a0000000-0000-0000-0000-0000000000b1', false);
  SELECT count(*) INTO n FROM public.import_maintenance_parts_sheet('fa000000-0000-0000-0000-0000000000b1', '2026-11-01',
      '[{"description":"Vertical rubber","opening":86,"new_stock":0,"total_stock":86,"qty_out":2,"received_by":"Mike","closing":84},
        {"description":"Selonoid valve 210","opening":0,"new_stock":1,"total_stock":1,"qty_out":0,"closing":1},
        {"description":"Air cylinder sensor","opening":0,"new_stock":0,"total_stock":0,"qty_out":0,"closing":0}]'::jsonb)
   WHERE result LIKE 'loaded%';
  PERFORM pg_temp.check(n = 3, 'three loaded');
  PERFORM pg_temp.check((SELECT quantity_on_hand FROM maintenance_parts WHERE name = 'VERTICAL RUBBER' AND factory_id = 'fa000000-0000-0000-0000-0000000000b1') = 84, 'stock = closing');

  SELECT * INTO r FROM public.maintenance_parts_sheet('fa000000-0000-0000-0000-0000000000b1', '2026-11-01', '2026-11-30')
   WHERE name = 'VERTICAL RUBBER';
  PERFORM pg_temp.check(r.opening = 86 AND r.new_stock = 0 AND r.total_stock = 86 AND r.qty_out = 2
                        AND r.received_by = 'MIKE' AND r.closing = 84, 'November row');
  SELECT * INTO r FROM public.maintenance_parts_sheet('fa000000-0000-0000-0000-0000000000b1', '2026-12-01', '2026-12-31')
   WHERE name = 'VERTICAL RUBBER';
  PERFORM pg_temp.check(r.opening = 84 AND r.closing = 84 AND r.qty_out = 0, 'December opens at November closing');

  SELECT count(*) INTO n FROM public.import_maintenance_parts_sheet('fa000000-0000-0000-0000-0000000000b1', '2026-11-01',
      '[{"description":"VERTICAL  RUBBER","opening":86,"new_stock":0,"total_stock":86,"qty_out":2,"closing":84}]'::jsonb)
   WHERE result LIKE 'NOT loaded: already%';
  PERFORM pg_temp.check(n = 1, 'second run skipped');
  PERFORM pg_temp.check((SELECT quantity_on_hand FROM maintenance_parts WHERE name = 'VERTICAL RUBBER' AND factory_id = 'fa000000-0000-0000-0000-0000000000b1') = 84, 'not doubled');
END $$;
