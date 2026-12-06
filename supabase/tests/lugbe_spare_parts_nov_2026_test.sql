-- ============================================================================
-- Acceptance tests: Lugbe November 2026 spare parts sheet (20261206130000)
-- ============================================================================

INSERT INTO auth.users(id, email) VALUES ('a0000000-0000-0000-0000-0000000000c1', 'admin@lparts');
INSERT INTO user_roles(user_id, role, factory_id) VALUES
  ('a0000000-0000-0000-0000-0000000000c1', 'super_admin', NULL) ON CONFLICT DO NOTHING;

CREATE OR REPLACE FUNCTION pg_temp.check(p_ok boolean, p_msg text) RETURNS void LANGUAGE plpgsql AS $$
BEGIN IF p_ok IS NOT TRUE THEN RAISE EXCEPTION 'ASSERTION FAILED: %', p_msg; END IF; END;
$$;

-- @@ Test 1: all 301 rows in, November tallies, December opens at November closing
DO $$
DECLARE f uuid := (SELECT id FROM factories WHERE code = 'lugbe'); t record; r record;
BEGIN
  PERFORM set_config('test.uid', 'a0000000-0000-0000-0000-0000000000c1', false);
  PERFORM pg_temp.check((SELECT count(*) FROM maintenance_parts WHERE factory_id = f) = 301, '301 parts');
  PERFORM pg_temp.check((SELECT sum(quantity_on_hand) FROM maintenance_parts WHERE factory_id = f) = 2477, 'stock = closing 2,477');
  SELECT sum(opening) o, sum(new_stock) n, sum(total_stock) t, sum(qty_out) x, sum(closing) c INTO t
    FROM public.maintenance_parts_sheet(f, '2026-11-01', '2026-11-30');
  PERFORM pg_temp.check(t.o = 2574 AND t.n = 35 AND t.t = 2609 AND t.x = 132 AND t.c = 2477, 'November totals');
  SELECT * INTO r FROM public.maintenance_parts_sheet(f, '2026-11-01', '2026-11-30') WHERE name = 'BLUE SEAL VASELINE';
  PERFORM pg_temp.check(r.part_number = '092' AND r.opening = 1 AND r.new_stock = 2 AND r.qty_out = 3
                        AND r.received_by = 'MMS' AND r.closing = 0, 'row 92');
  SELECT * INTO r FROM public.maintenance_parts_sheet(f, '2026-12-01', '2026-12-06') WHERE name = 'VERTICAL RUBBER';
  PERFORM pg_temp.check(r.opening = 84 AND r.closing = 84, 'December opens at 84');
END $$;
