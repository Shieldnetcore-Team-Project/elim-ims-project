-- ============================================================================
-- Acceptance tests: Lugbe Vehicle/Drivers, petrol deposit, November 2026
-- maintenance report (20261206140000)
-- ============================================================================

INSERT INTO auth.users(id, email) VALUES ('a0000000-0000-0000-0000-0000000000d1', 'admin@lnov');
INSERT INTO user_roles(user_id, role, factory_id) VALUES
  ('a0000000-0000-0000-0000-0000000000d1', 'super_admin', NULL) ON CONFLICT DO NOTHING;

CREATE OR REPLACE FUNCTION pg_temp.check(p_ok boolean, p_msg text) RETURNS void LANGUAGE plpgsql AS $$
BEGIN IF p_ok IS NOT TRUE THEN RAISE EXCEPTION 'ASSERTION FAILED: %', p_msg; END IF; END;
$$;

-- @@ Test 1: November loaded -- Store closing, petrol, sections, vehicles
DO $$
DECLARE f uuid := (SELECT id FROM factories WHERE code = 'lugbe'); l jsonb; v numeric;
BEGIN
  PERFORM set_config('test.uid', 'a0000000-0000-0000-0000-0000000000d1', false);
  PERFORM pg_temp.check((SELECT current_stock FROM raw_materials WHERE factory_id = f AND name = 'DIESEL (BIG TANK - 600KVA)') = 2900, 'big tank 2,900');
  PERFORM pg_temp.check((SELECT current_stock FROM raw_materials WHERE factory_id = f AND name = 'DIESEL (SMALL TANK - 55KVA)') = 0, 'small tank 0');
  PERFORM pg_temp.check((SELECT current_stock FROM raw_materials WHERE factory_id = f AND name = 'ENGINE OIL (ERESKON)') = 487, 'oil 487');
  PERFORM pg_temp.check((SELECT current_stock FROM raw_materials WHERE factory_id = f AND name = 'ENGINE OIL CLASSIC') = 0, 'classic 0');
  PERFORM pg_temp.check((SELECT maintenance_kind FROM raw_materials WHERE factory_id = f AND name = 'PETROL') IS NULL, 'petrol item off');
  -- Store ledger chain unbroken
  PERFORM pg_temp.check(NOT EXISTS (
    SELECT 1 FROM (SELECT quantity_before, lag(quantity_after) OVER (PARTITION BY mv.material_id ORDER BY mv.created_at) AS prev
                     FROM raw_material_movements mv JOIN raw_materials m ON m.id = mv.material_id
                    WHERE m.factory_id = f AND m.maintenance_kind IN ('fuel', 'oil')) x
     WHERE prev IS NOT NULL AND prev <> quantity_before), 'ledger chain');
  PERFORM pg_temp.check((SELECT sum(amount) FROM maintenance_expenses WHERE factory_id = f AND line_kind = 'fuel'
                           AND expense_date BETWEEN '2026-11-01' AND '2026-11-30') = 18882000, 'diesel N18,882,000');
  PERFORM pg_temp.check((SELECT sum(amount) FROM maintenance_expenses WHERE factory_id = f AND line_kind = 'petrol') = 3589288, 'petrol fills');
  PERFORM pg_temp.check((SELECT sum(amount) FROM maintenance_expenses WHERE factory_id = f AND area = 'transport') = 121200, 'transport');
  PERFORM pg_temp.check((SELECT sum(amount) FROM maintenance_expenses WHERE factory_id = f AND area = 'blowing') = 58300, 'blowing');
  PERFORM pg_temp.check((SELECT sum(amount) FROM maintenance_expenses WHERE factory_id = f AND area = 'power') = 2180874.91, 'power');
  PERFORM pg_temp.check((SELECT sum(e.amount) FROM maintenance_expenses e JOIN vehicles v ON v.id = e.vehicle_id
                          WHERE v.plate_number = 'ABC 443 AU' AND e.line_kind = 'repair') = 714400, 'E3 repairs');
  PERFORM pg_temp.check((SELECT sum(e.amount) FROM maintenance_expenses e JOIN vehicles v ON v.id = e.vehicle_id
                          WHERE v.plate_number = 'GWA 90A XF' AND e.line_kind = 'petrol') = 630125, 'Abraham fuel');
  PERFORM pg_temp.check((SELECT driver_name || '/' || marketer_name FROM vehicles WHERE factory_id = f AND plate_number = 'YAB 133 XC') = 'SUNDAY/AMEH', 'driver profile');
  PERFORM pg_temp.check(NOT EXISTS (SELECT 1 FROM maintenance_expenses WHERE factory_id = f AND receipt_ref = 'LUG-NOV-2026'
                                      AND approval_status <> 'approved'), 'all approved');

  l := public.maintenance_petrol_ledger(f, '2026-11-01', '2026-11-30');
  PERFORM pg_temp.check((l->>'opening')::numeric = -750549, 'Nov opening');
  l := public.maintenance_petrol_ledger(f, '2026-12-01', '2026-12-31');
  PERFORM pg_temp.check((l->>'opening')::numeric = 2621163, 'Dec opening');
END $$;

-- @@ Test 2: a petrol deposit and fill move the balance; a section is kept
DO $$
DECLARE f uuid := (SELECT id FROM factories WHERE code = 'lugbe'); l jsonb; r jsonb;
BEGIN
  PERFORM set_config('test.uid', 'a0000000-0000-0000-0000-0000000000d1', false);
  PERFORM public.save_maintenance_petrol_money(jsonb_build_object('factory_id', f, 'entry_date', '2026-12-02', 'amount', 1000000));
  PERFORM public.save_maintenance_petrol(jsonb_build_object('factory_id', f, 'expense_date', '2026-12-03',
            'vehicle_id', (SELECT id FROM vehicles WHERE factory_id = f AND plate_number = 'BWR 174 XB'),
            'driver_name', 'obinna', 'quantity', 50, 'unit_price', 1240));
  l := public.maintenance_petrol_ledger(f, '2026-12-04', '2026-12-31');
  PERFORM pg_temp.check((l->>'opening')::numeric = 2621163 + 1000000 - 62000, 'balance after deposit and fill');
  r := public.save_maintenance_entry(jsonb_build_object('factory_id', f, 'kind', 'purchase', 'area', 'blowing',
            'expense_date', '2026-12-03', 'description', 'Tuner bolt', 'amount', 2000));
  PERFORM pg_temp.check((SELECT area FROM maintenance_expenses WHERE id = (r->>'id')::uuid) = 'blowing', 'area kept');
END $$;
