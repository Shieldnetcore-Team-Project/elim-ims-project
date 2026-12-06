-- ============================================================================
-- Lugbe Maintenance: Vehicle/Drivers, approved expenses by section, petrol
-- deposit, Reports -- and the November 2026 maintenance report loaded
-- ----------------------------------------------------------------------------
-- User (2026-12-06), with the "Diesel purchase report for November 2026 ...
-- Summarised maintenance report November 2026" sheet: "the reports should
-- have an output with these records, enter all the drivers and plate number,
-- vehicle name and all the records required for each driver profile in
-- vehicle tab inside maintenance and change the tab name to Vehicle/Drivers;
-- change monthly sheet tab name to Reports where all report can be printed
-- under maintenance, and make sure all records in the screenshot is
-- captured". Chosen: December starts from the November closing figures, and
-- November's lines are loaded as history.
--
-- 1. vehicles: driver_name, marketer_name (DRIVER/MKTER on the sheet),
--    vehicle_name (DYNA / BUS / COROLLA ...), remarks (BUCKET WORK, ON
--    REPAIR ...). The Lugbe fleet from the sheet is entered / updated.
-- 2. maintenance_expenses.area: which "Approved expenses on ..." section a
--    line belongs to (vehicles, blowing, bottle line, jug, sachet line,
--    power supply, site work, 600KVA / 55KVA gen, compressor, general
--    factory, transport). save_maintenance_entry takes it.
-- 3. Petrol is a money deposit at the filling station (section B): new
--    maintenance_petrol_money (b/f balance, deposits) and petrol fills
--    (maintenance_expenses line 'petrol': vehicle, driver, litres, amount).
--    Balance = b/f + deposits - fills. RPCs save_maintenance_petrol,
--    save_maintenance_petrol_money, delete_maintenance_petrol_money,
--    maintenance_petrol_ledger. The Store's PETROL item is no longer used by
--    Maintenance (it held nothing).
-- 4. November 2026 history (all lines dated in November, approved, locked):
--    diesel big tank 3,000 L opening, 4,750 + 5,000 L bought, 9,850 L used
--    (600KVA / 55KVA) -> 2,900 L; small tank 250 L in and used -> 0;
--    engine oil (Ereskon) 64 + 605 - 182 -> 487 L; petrol b/f -750,549 +
--    deposits 7,000,000 - fills; every approved expense (sections D, E);
--    electricity 11KVA / 33KVA. Engine Oil Classic / Rubia and the earlier
--    6 Dec b/f of the tanks are replaced by these figures. Petrol starts
--    December at the sheet's N2,621,163 (its fills add to N3,589,288, the
--    sheet says N3,628,288 -- N39,000 apart).
-- Run after 20261206110000. Safe to run again. Shows a result table.
-- ============================================================================

-- ---------------------------------------------------------------- columns
ALTER TABLE public.vehicles
  ADD COLUMN IF NOT EXISTS driver_name text,
  ADD COLUMN IF NOT EXISTS marketer_name text,
  ADD COLUMN IF NOT EXISTS vehicle_name text,
  ADD COLUMN IF NOT EXISTS remarks text;

ALTER TABLE public.maintenance_expenses ADD COLUMN IF NOT EXISTS area text;
ALTER TABLE public.maintenance_expenses DROP CONSTRAINT IF EXISTS maintenance_expenses_area_chk;
ALTER TABLE public.maintenance_expenses ADD CONSTRAINT maintenance_expenses_area_chk
  CHECK (area IS NULL OR area IN ('vehicles', 'blowing', 'bottle_line', 'jug_line', 'sachet_line', 'power', 'site_work',
                                  'gen_600kva', 'gen_55kva', 'compressor', 'general', 'transport'));

ALTER TABLE public.maintenance_expenses DROP CONSTRAINT IF EXISTS maintenance_expenses_line_kind_chk;
ALTER TABLE public.maintenance_expenses ADD CONSTRAINT maintenance_expenses_line_kind_chk
  CHECK (line_kind IS NULL OR line_kind IN ('part', 'fuel', 'oil', 'solvent', 'purchase', 'repair', 'electricity', 'petrol'));

-- ---------------------------------------------------------------- petrol money
CREATE TABLE IF NOT EXISTS public.maintenance_petrol_money (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  factory_id uuid NOT NULL REFERENCES public.factories(id) ON DELETE CASCADE,
  entry_date date NOT NULL,
  kind text NOT NULL CHECK (kind IN ('bf', 'deposit')),
  amount numeric(14,2) NOT NULL CHECK (kind = 'bf' OR amount > 0),
  reference text,
  notes text,
  recorded_by uuid REFERENCES auth.users(id),
  recorded_by_name text,
  created_at timestamptz NOT NULL DEFAULT now()
);
CREATE UNIQUE INDEX IF NOT EXISTS maintenance_petrol_money_bf_uq
  ON public.maintenance_petrol_money(factory_id, entry_date) WHERE kind = 'bf';
GRANT SELECT ON public.maintenance_petrol_money TO authenticated;
GRANT ALL ON public.maintenance_petrol_money TO service_role;
ALTER TABLE public.maintenance_petrol_money ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS "maintenance read petrol money" ON public.maintenance_petrol_money;
CREATE POLICY "maintenance read petrol money" ON public.maintenance_petrol_money FOR SELECT TO authenticated
  USING (public._maintenance_reader(auth.uid()));

-- payload: { id?, factory_id, entry_date, kind: 'deposit'|'bf', amount, reference?, notes? }
CREATE OR REPLACE FUNCTION public.save_maintenance_petrol_money(payload jsonb)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE
  v_uid uuid := auth.uid();
  v_id uuid := NULLIF(payload->>'id', '')::uuid;
  v_factory uuid := NULLIF(payload->>'factory_id', '')::uuid;
  v_kind text := COALESCE(NULLIF(payload->>'kind', ''), 'deposit');
  v_date date := COALESCE(NULLIF(payload->>'entry_date', '')::date, (now() AT TIME ZONE 'Africa/Lagos')::date);
  v_amount numeric := NULLIF(payload->>'amount', '')::numeric;
  v_name text := (SELECT COALESCE(NULLIF(full_name, ''), email) FROM profiles WHERE id = auth.uid());
BEGIN
  IF v_factory IS NULL THEN RAISE EXCEPTION 'factory_id required'; END IF;
  IF NOT public.has_permission(v_uid, 'logistics'::module_key,
                               (CASE WHEN v_id IS NULL THEN 'create' ELSE 'edit' END)::action_key) THEN
    RAISE EXCEPTION 'Insufficient permissions';
  END IF;
  IF v_kind NOT IN ('bf', 'deposit') THEN RAISE EXCEPTION 'Unknown entry'; END IF;
  IF v_amount IS NULL OR (v_kind = 'deposit' AND v_amount <= 0) THEN RAISE EXCEPTION 'Enter the amount'; END IF;
  IF v_date > (now() AT TIME ZONE 'Africa/Lagos')::date THEN RAISE EXCEPTION 'The date cannot be in the future'; END IF;
  IF v_kind = 'bf' AND EXISTS (SELECT 1 FROM maintenance_petrol_money
                                WHERE factory_id = v_factory AND kind = 'bf' AND entry_date = v_date
                                  AND id IS DISTINCT FROM v_id) THEN
    RAISE EXCEPTION 'There is already a balance brought forward on that day';
  END IF;
  IF v_id IS NULL THEN
    INSERT INTO maintenance_petrol_money(factory_id, entry_date, kind, amount, reference, notes, recorded_by, recorded_by_name)
    VALUES (v_factory, v_date, v_kind, v_amount, NULLIF(btrim(COALESCE(payload->>'reference', '')), ''),
            NULLIF(btrim(COALESCE(payload->>'notes', '')), ''), v_uid, v_name)
    RETURNING id INTO v_id;
  ELSE
    UPDATE maintenance_petrol_money
       SET entry_date = v_date, kind = v_kind, amount = v_amount,
           reference = NULLIF(btrim(COALESCE(payload->>'reference', '')), ''),
           notes = NULLIF(btrim(COALESCE(payload->>'notes', '')), '')
     WHERE id = v_id AND factory_id = v_factory;
    IF NOT FOUND THEN RAISE EXCEPTION 'Entry not found'; END IF;
  END IF;
  INSERT INTO audit_logs(user_id, factory_id, action, entity, entity_id, new_value)
  VALUES (v_uid, v_factory, 'maintenance_petrol_money', 'maintenance_petrol_money', v_id::text,
          jsonb_build_object('kind', v_kind, 'date', v_date, 'amount', v_amount));
  RETURN jsonb_build_object('id', v_id);
END;
$$;
REVOKE ALL ON FUNCTION public.save_maintenance_petrol_money(jsonb) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.save_maintenance_petrol_money(jsonb) TO authenticated;

CREATE OR REPLACE FUNCTION public.delete_maintenance_petrol_money(p_id uuid)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE v maintenance_petrol_money%ROWTYPE;
BEGIN
  IF NOT public.has_permission(auth.uid(), 'logistics'::module_key, 'delete'::action_key) THEN
    RAISE EXCEPTION 'Insufficient permissions';
  END IF;
  DELETE FROM maintenance_petrol_money WHERE id = p_id RETURNING * INTO v;
  IF v.id IS NULL THEN RAISE EXCEPTION 'Entry not found'; END IF;
  INSERT INTO audit_logs(user_id, factory_id, action, entity, entity_id, old_value)
  VALUES (auth.uid(), v.factory_id, 'delete_maintenance_petrol_money', 'maintenance_petrol_money', p_id::text, to_jsonb(v));
END;
$$;
REVOKE ALL ON FUNCTION public.delete_maintenance_petrol_money(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.delete_maintenance_petrol_money(uuid) TO authenticated;

-- Balance at the start of p_from (the latest b/f on or before it, plus
-- deposits, less fills since), and the period's b/f and deposits.
CREATE OR REPLACE FUNCTION public.maintenance_petrol_ledger(p_factory uuid, p_from date, p_to date)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public AS $$
DECLARE
  v_bf maintenance_petrol_money%ROWTYPE;
  v_start date;
  v_open numeric;
BEGIN
  IF NOT public._maintenance_reader(auth.uid()) THEN RAISE EXCEPTION 'Insufficient permissions'; END IF;
  SELECT * INTO v_bf FROM maintenance_petrol_money
   WHERE factory_id = p_factory AND kind = 'bf' AND entry_date <= p_from
   ORDER BY entry_date DESC LIMIT 1;
  v_start := COALESCE(v_bf.entry_date, '1900-01-01'::date);
  v_open := COALESCE(v_bf.amount, 0)
          + COALESCE((SELECT SUM(amount) FROM maintenance_petrol_money
                       WHERE factory_id = p_factory AND kind = 'deposit'
                         AND entry_date >= v_start AND entry_date < p_from), 0)
          - COALESCE((SELECT SUM(amount) FROM maintenance_expenses
                       WHERE factory_id = p_factory AND line_kind = 'petrol'
                         AND expense_date >= v_start AND expense_date < p_from), 0);
  RETURN jsonb_build_object(
    'opening', v_open,
    'money', COALESCE((
      SELECT jsonb_agg(jsonb_build_object('id', m.id, 'entry_date', m.entry_date, 'kind', m.kind, 'amount', m.amount,
                                          'reference', m.reference, 'notes', m.notes, 'by', m.recorded_by_name)
                       ORDER BY m.entry_date, (m.kind <> 'bf'), m.created_at)
        FROM maintenance_petrol_money m
       WHERE m.factory_id = p_factory AND m.entry_date BETWEEN p_from AND p_to), '[]'::jsonb));
END;
$$;
REVOKE ALL ON FUNCTION public.maintenance_petrol_ledger(uuid, date, date) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.maintenance_petrol_ledger(uuid, date, date) TO authenticated;

-- payload: { id?, factory_id, expense_date, vehicle_id?, asset_name?, driver_name?, quantity?, unit_price?, amount?, description? }
CREATE OR REPLACE FUNCTION public.save_maintenance_petrol(payload jsonb)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE
  v_uid uuid := auth.uid();
  v_id uuid := NULLIF(payload->>'id', '')::uuid;
  v_factory uuid := NULLIF(payload->>'factory_id', '')::uuid;
  v_date date := COALESCE(NULLIF(payload->>'expense_date', '')::date, (now() AT TIME ZONE 'Africa/Lagos')::date);
  v_vehicle uuid := NULLIF(payload->>'vehicle_id', '')::uuid;
  v_asset text := NULLIF(upper(btrim(COALESCE(payload->>'asset_name', ''))), '');
  v_driver text := NULLIF(upper(btrim(COALESCE(payload->>'driver_name', ''))), '');
  v_qty numeric := NULLIF(NULLIF(payload->>'quantity', '')::numeric, 0);
  v_rate numeric := NULLIF(NULLIF(payload->>'unit_price', '')::numeric, 0);
  v_amount numeric := NULLIF(NULLIF(payload->>'amount', '')::numeric, 0);
  v_desc text := NULLIF(btrim(COALESCE(payload->>'description', '')), '');
  v_name text := (SELECT COALESCE(NULLIF(full_name, ''), email) FROM profiles WHERE id = auth.uid());
  v_number text;
BEGIN
  IF v_factory IS NULL THEN RAISE EXCEPTION 'factory_id required'; END IF;
  IF NOT public.has_permission(v_uid, 'logistics'::module_key,
                               (CASE WHEN v_id IS NULL THEN 'create' ELSE 'edit' END)::action_key) THEN
    RAISE EXCEPTION 'Insufficient permissions';
  END IF;
  IF v_date > (now() AT TIME ZONE 'Africa/Lagos')::date THEN RAISE EXCEPTION 'The date cannot be in the future'; END IF;
  IF v_vehicle IS NULL AND v_asset IS NULL THEN RAISE EXCEPTION 'Pick the vehicle or type what it was for'; END IF;
  IF v_vehicle IS NOT NULL AND NOT EXISTS (SELECT 1 FROM vehicles WHERE id = v_vehicle AND factory_id = v_factory) THEN
    RAISE EXCEPTION 'That vehicle is not in this factory';
  END IF;
  IF v_qty IS NOT NULL AND v_qty < 0 THEN RAISE EXCEPTION 'Litres cannot be below 0'; END IF;
  v_amount := COALESCE(v_amount, round(COALESCE(v_qty, 0) * COALESCE(v_rate, 0), 2));
  IF v_amount <= 0 THEN RAISE EXCEPTION 'Enter the amount'; END IF;
  v_rate := COALESCE(v_rate, CASE WHEN v_qty > 0 THEN round(v_amount / v_qty, 2) END);

  IF v_id IS NULL THEN
    v_number := public.next_maintenance_expense_number(v_factory);
    INSERT INTO maintenance_expenses(factory_id, expense_number, expense_date, category, description, amount,
                                     vehicle_id, asset_name, driver_name, line_kind, quantity, unit_price,
                                     recorded_by, recorded_by_name)
    VALUES (v_factory, v_number, v_date, 'FUEL', COALESCE(v_desc, 'PETROL'), v_amount,
            v_vehicle, CASE WHEN v_vehicle IS NULL THEN v_asset END, v_driver, 'petrol', v_qty, v_rate, v_uid, v_name)
    RETURNING id INTO v_id;
  ELSE
    UPDATE maintenance_expenses
       SET expense_date = v_date, description = COALESCE(v_desc, 'PETROL'), amount = v_amount,
           vehicle_id = v_vehicle, asset_name = CASE WHEN v_vehicle IS NULL THEN v_asset END,
           driver_name = v_driver, quantity = v_qty, unit_price = v_rate,
           updated_by_name = v_name, updated_at = now()
     WHERE id = v_id AND factory_id = v_factory AND line_kind = 'petrol'
     RETURNING expense_number INTO v_number;
    IF v_number IS NULL THEN RAISE EXCEPTION 'Entry not found'; END IF;
  END IF;
  RETURN jsonb_build_object('id', v_id, 'expense_number', v_number);
END;
$$;
REVOKE ALL ON FUNCTION public.save_maintenance_petrol(jsonb) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.save_maintenance_petrol(jsonb) TO authenticated;

-- ---------------------------------------------------------------- entries with a section
-- payload: { id?, factory_id, kind: 'purchase'|'repair'|'electricity', area?, expense_date, description, amount,
--   vehicle_id?, asset_name?, approved_by?, paid_by?, payment_method?, details? }
-- area left empty: 'vehicles' for a vehicle, 'power' for electricity, else 'general'.
CREATE OR REPLACE FUNCTION public.save_maintenance_entry(payload jsonb)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE
  v_uid uuid := auth.uid();
  v_id uuid := NULLIF(payload->>'id', '')::uuid;
  v_factory uuid := NULLIF(payload->>'factory_id', '')::uuid;
  v_kind text := payload->>'kind';
  v_date date := COALESCE(NULLIF(payload->>'expense_date', '')::date, (now() AT TIME ZONE 'Africa/Lagos')::date);
  v_amount numeric := NULLIF(payload->>'amount', '')::numeric;
  v_vehicle uuid := NULLIF(payload->>'vehicle_id', '')::uuid;
  v_desc text := NULLIF(btrim(COALESCE(payload->>'description', '')), '');
  v_area text := NULLIF(payload->>'area', '');
  v_name text := (SELECT COALESCE(NULLIF(full_name, ''), email) FROM profiles WHERE id = auth.uid());
  v_cat text;
  v_number text;
BEGIN
  IF v_factory IS NULL THEN RAISE EXCEPTION 'factory_id required'; END IF;
  IF v_kind NOT IN ('purchase', 'repair', 'electricity') THEN RAISE EXCEPTION 'Unknown entry'; END IF;
  IF v_amount IS NULL OR v_amount <= 0 THEN RAISE EXCEPTION 'Enter an amount above 0'; END IF;
  IF v_date > (now() AT TIME ZONE 'Africa/Lagos')::date THEN RAISE EXCEPTION 'The date cannot be in the future'; END IF;
  IF v_kind <> 'electricity' AND v_desc IS NULL THEN RAISE EXCEPTION 'Describe it'; END IF;
  IF v_vehicle IS NOT NULL AND NOT EXISTS (SELECT 1 FROM vehicles WHERE id = v_vehicle AND factory_id = v_factory) THEN
    RAISE EXCEPTION 'That vehicle is not in this factory';
  END IF;
  v_area := COALESCE(v_area, CASE WHEN v_kind = 'electricity' THEN 'power'
                                  WHEN v_vehicle IS NOT NULL THEN 'vehicles' ELSE 'general' END);
  IF v_area NOT IN ('vehicles', 'blowing', 'bottle_line', 'jug_line', 'sachet_line', 'power', 'site_work',
                    'gen_600kva', 'gen_55kva', 'compressor', 'general', 'transport') THEN
    RAISE EXCEPTION 'Unknown section';
  END IF;
  v_cat := CASE WHEN v_kind = 'electricity' THEN 'NEPA' WHEN v_area = 'transport' THEN 'TRANSPORT'
                WHEN v_kind = 'repair' THEN 'REPAIRS & SERVICES' ELSE 'APPROVED PURCHASES' END;

  IF v_id IS NULL THEN
    IF NOT public.has_permission(v_uid, 'logistics'::module_key, 'create'::action_key) THEN
      RAISE EXCEPTION 'Insufficient permissions';
    END IF;
    v_number := public.next_maintenance_expense_number(v_factory);
    INSERT INTO maintenance_expenses(factory_id, expense_number, expense_date, category, description, amount,
                                     payment_method, vehicle_id, asset_name, line_kind, area, approved_by_text, paid_by_text,
                                     details, recorded_by, recorded_by_name)
    VALUES (v_factory, v_number, v_date, v_cat, COALESCE(v_desc, 'Electricity bill'), v_amount,
            NULLIF(btrim(COALESCE(payload->>'payment_method', '')), ''),
            v_vehicle, CASE WHEN v_vehicle IS NULL THEN NULLIF(upper(btrim(COALESCE(payload->>'asset_name', ''))), '') END,
            v_kind, v_area, NULLIF(btrim(COALESCE(payload->>'approved_by', '')), ''),
            NULLIF(btrim(COALESCE(payload->>'paid_by', '')), ''),
            CASE WHEN jsonb_typeof(payload->'details') = 'object' THEN payload->'details' END,
            v_uid, v_name)
    RETURNING id INTO v_id;
  ELSE
    IF NOT public.has_permission(v_uid, 'logistics'::module_key, 'edit'::action_key) THEN
      RAISE EXCEPTION 'Insufficient permissions';
    END IF;
    UPDATE maintenance_expenses
       SET expense_date = v_date, category = v_cat, description = COALESCE(v_desc, 'Electricity bill'), amount = v_amount,
           payment_method = NULLIF(btrim(COALESCE(payload->>'payment_method', '')), ''),
           vehicle_id = v_vehicle,
           asset_name = CASE WHEN v_vehicle IS NULL THEN NULLIF(upper(btrim(COALESCE(payload->>'asset_name', ''))), '') END,
           line_kind = v_kind, area = v_area,
           approved_by_text = NULLIF(btrim(COALESCE(payload->>'approved_by', '')), ''),
           paid_by_text = NULLIF(btrim(COALESCE(payload->>'paid_by', '')), ''),
           details = CASE WHEN jsonb_typeof(payload->'details') = 'object' THEN payload->'details' END,
           updated_by_name = v_name, updated_at = now()
     WHERE id = v_id AND factory_id = v_factory AND movement_id IS NULL
     RETURNING expense_number INTO v_number;
    IF v_number IS NULL THEN RAISE EXCEPTION 'Entry not found'; END IF;
  END IF;
  RETURN jsonb_build_object('id', v_id, 'expense_number', v_number);
END;
$$;
REVOKE ALL ON FUNCTION public.save_maintenance_entry(jsonb) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.save_maintenance_entry(jsonb) TO authenticated;

-- existing approved purchases / repairs / bills get their section
UPDATE public.maintenance_expenses
   SET area = CASE WHEN line_kind = 'electricity' THEN 'power' WHEN vehicle_id IS NOT NULL THEN 'vehicles' ELSE 'general' END
 WHERE area IS NULL AND line_kind IN ('purchase', 'repair', 'electricity') AND approval_status <> 'approved';

-- ---------------------------------------------------------------- November 2026 (Lugbe)
CREATE TEMP TABLE IF NOT EXISTS _nov_report(n serial, what text, detail text) ON COMMIT PRESERVE ROWS;
TRUNCATE _nov_report;

CREATE OR REPLACE FUNCTION pg_temp._nov_at(p_day int, p_seq int) RETURNS timestamptz LANGUAGE sql AS $$
  SELECT ((make_date(2026, 11, p_day)::timestamp + time '12:00' + p_seq * interval '1 minute') AT TIME ZONE 'Africa/Lagos');
$$;

-- one Store line, keeping quantity_before / after and the stock in step
CREATE OR REPLACE FUNCTION pg_temp._nov_move(p_mat uuid, p_type text, p_qty numeric, p_cost numeric, p_ref text,
                                            p_reason text, p_at timestamptz)
RETURNS uuid LANGUAGE plpgsql AS $$
DECLARE v_cur numeric; v_after numeric; v_factory uuid; v_id uuid;
BEGIN
  SELECT current_stock, factory_id INTO v_cur, v_factory FROM raw_materials WHERE id = p_mat FOR UPDATE;
  v_after := v_cur + CASE WHEN p_type = 'issued' THEN -p_qty ELSE p_qty END;
  IF v_after < 0 THEN RAISE EXCEPTION 'Store would go below 0 at % (%)', p_reason, p_at; END IF;
  INSERT INTO raw_material_movements(factory_id, material_id, movement_type, quantity, unit_cost, reference, reason,
                                     user_id, quantity_before, quantity_after, created_at)
  VALUES (v_factory, p_mat, p_type::movement_type, p_qty, COALESCE(p_cost, 0), p_ref, p_reason, NULL, v_cur, v_after, p_at)
  RETURNING id INTO v_id;
  UPDATE raw_materials
     SET current_stock = v_after,
         unit_cost = CASE WHEN p_type = 'received' AND p_cost > 0 THEN p_cost ELSE unit_cost END,
         updated_at = now()
   WHERE id = p_mat;
  RETURN v_id;
END;
$$;

CREATE OR REPLACE FUNCTION pg_temp._nov_exp(p_factory uuid, p_n int, p_day int, p_cat text, p_desc text, p_amount numeric,
                                           p_vehicle uuid, p_asset text, p_driver text, p_kind text, p_area text,
                                           p_qty numeric, p_rate numeric, p_mat uuid, p_mv uuid)
RETURNS void LANGUAGE sql AS $$
  INSERT INTO maintenance_expenses(factory_id, expense_number, expense_date, category, description, amount,
                                   vehicle_id, asset_name, driver_name, line_kind, area, quantity, unit_price,
                                   material_id, movement_id, approved_by_text, paid_by_text, receipt_ref,
                                   recorded_by_name, approval_status, reviewed_by_name, reviewed_at, review_note)
  VALUES (p_factory, 'NOV26-' || lpad(p_n::text, 4, '0'), make_date(2026, 11, p_day), p_cat, p_desc, p_amount,
          p_vehicle, CASE WHEN p_vehicle IS NULL THEN p_asset END, p_driver, p_kind, p_area, p_qty, p_rate,
          p_mat, p_mv, 'MD/CEO', 'ACCOUNT', 'LUG-NOV-2026',
          'November 2026 maintenance report', 'approved', 'November 2026 maintenance report', now(),
          'Loaded from the approved November 2026 maintenance report');
$$;

DO $$
DECLARE
  v_f uuid := (SELECT id FROM factories WHERE code = 'lugbe');
  v_bfref constant text := 'LUG-MAINT-BF-2026-12-06';
  v_ref constant text := 'LUG-NOV-2026';
  v_big uuid; v_small uuid; v_classic uuid; v_rubia uuid; v_petrol uuid; v_oil uuid;
  v_veh jsonb := '{}'::jsonb;
  v_id uuid; v_mv uuid;
  v_n int := 0; v_seq int := 0;
  r record;
  v_cnt int;
BEGIN
  IF v_f IS NULL THEN INSERT INTO _nov_report(what, detail) VALUES ('Skipped', 'no Lugbe factory'); RETURN; END IF;

  -- ---- vehicles / drivers
  FOR r IN SELECT * FROM (VALUES
      (1, 'BWR 174 XB', 'BUS', 'bus', NULL, NULL, 'OBINNA', 'DAVID', NULL),
      (2, 'GWA 611 XS', 'BUS', 'bus', NULL, NULL, 'ISAIAH', 'EZRA', 'CONSUMER BUS'),
      (3, 'ABC 443 AU', 'DYNA', 'truck', 'Toyota', 'Dyna', 'PETER', 'USMAN', 'BUCKET WORK'),
      (4, 'GWA 91 XB', 'BUS', 'bus', NULL, NULL, 'USMAN', NULL, 'ON REPAIR'),
      (5, 'GWA 90A XF', 'DYNA', 'truck', 'Toyota', 'Dyna', 'ABRAHAM', 'CHEERS / EMMA', NULL),
      (6, 'GWA 90C XF', 'DYNA', 'truck', 'Toyota', 'Dyna', 'CHRISTOPHER', 'SUCCESS', 'BUCKET WORK'),
      (7, 'YAB 133 XC', 'DYNA', 'truck', 'Toyota', 'Dyna', 'SUNDAY', 'AMEH', 'BUCKET WORK'),
      (8, 'ABJ 675 XP', 'FLOATING DYNA', 'truck', 'Toyota', 'Dyna', 'OBED', NULL, NULL),
      (9, 'LEM 355 TK', 'COROLLA', 'car', 'Toyota', 'Corolla', 'OFFICIAL', NULL, 'ON REPAIR'),
      (10, 'SIENA', 'SIENNA', 'car', 'Toyota', 'Sienna', 'STAFF', NULL, NULL)
    ) AS t(ord, plate, vname, vtype, brand, model, driver, marketer, remarks) ORDER BY ord LOOP
    v_id := NULL;
    SELECT id INTO v_id FROM vehicles
     WHERE factory_id = v_f AND upper(replace(plate_number, ' ', '')) = upper(replace(r.plate, ' ', ''));
    IF v_id IS NULL THEN
      INSERT INTO vehicles(factory_id, plate_number, vehicle_name, vehicle_type, brand, model, make_model,
                           driver_name, marketer_name, remarks, status)
      VALUES (v_f, r.plate, r.vname, r.vtype, r.brand, r.model, NULLIF(concat_ws(' ', r.brand, r.model), ''),
              r.driver, r.marketer, r.remarks, CASE WHEN r.remarks = 'ON REPAIR' THEN 'maintenance' ELSE 'active' END)
      RETURNING id INTO v_id;
      INSERT INTO _nov_report(what, detail) VALUES ('Vehicle ' || r.plate, 'added: ' || r.vname || ', driver ' || r.driver
                                                     || COALESCE(' / ' || r.marketer, ''));
    ELSE
      UPDATE vehicles
         SET vehicle_name = COALESCE(vehicle_name, r.vname), vehicle_type = COALESCE(vehicle_type, r.vtype),
             brand = COALESCE(brand, r.brand), model = COALESCE(model, r.model),
             driver_name = r.driver, marketer_name = r.marketer, remarks = r.remarks, updated_at = now()
       WHERE id = v_id;
      INSERT INTO _nov_report(what, detail) VALUES ('Vehicle ' || r.plate, 'updated: driver ' || r.driver
                                                     || COALESCE(' / ' || r.marketer, ''));
    END IF;
    v_veh := v_veh || jsonb_build_object(r.plate, v_id);
  END LOOP;

  IF EXISTS (SELECT 1 FROM maintenance_expenses WHERE factory_id = v_f AND receipt_ref = v_ref) THEN
    INSERT INTO _nov_report(what, detail) VALUES ('November 2026', 'already loaded -- left as is');
    RETURN;
  END IF;

  -- ---- Store items
  SELECT id INTO v_big FROM raw_materials WHERE factory_id = v_f AND upper(name) = 'DIESEL (BIG TANK - 600KVA)';
  SELECT id INTO v_small FROM raw_materials WHERE factory_id = v_f AND upper(name) = 'DIESEL (SMALL TANK - 55KVA)';
  SELECT id INTO v_classic FROM raw_materials WHERE factory_id = v_f AND upper(name) = 'ENGINE OIL CLASSIC';
  SELECT id INTO v_rubia FROM raw_materials WHERE factory_id = v_f AND upper(name) = 'ENGINE OIL RUBIA';
  SELECT id INTO v_petrol FROM raw_materials WHERE factory_id = v_f AND upper(name) = 'PETROL';
  IF v_big IS NULL OR v_small IS NULL THEN
    RAISE EXCEPTION 'Run 20261206110000_lugbe_maintenance_fuel_sheet.sql first (the Lugbe diesel tanks are not in the Store)';
  END IF;
  SELECT count(*) INTO v_cnt FROM raw_material_movements
   WHERE material_id IN (v_big, v_small, v_classic, v_rubia) AND COALESCE(reference, '') <> v_bfref;
  IF v_cnt > 0 THEN
    RAISE EXCEPTION 'Nothing loaded: the Lugbe diesel tanks / engine oil already have % Store line(s) after the b/f -- tell Claude', v_cnt;
  END IF;
  -- the earlier 6 Dec b/f gives way to November's figures
  DELETE FROM raw_material_movements WHERE material_id IN (v_big, v_small, v_classic, v_rubia) AND reference = v_bfref;
  UPDATE raw_materials SET current_stock = 0, current_value = 0, opening_stock = 0, updated_at = now()
   WHERE id IN (v_big, v_small, v_classic, v_rubia);
  INSERT INTO _nov_report(what, detail) VALUES ('Engine Oil Classic / Rubia', '0 -- November''s engine oil is Ereskon (487 L)');
  IF v_petrol IS NOT NULL AND NOT EXISTS (SELECT 1 FROM raw_material_movements WHERE material_id = v_petrol)
     AND COALESCE((SELECT current_stock FROM raw_materials WHERE id = v_petrol), 0) = 0 THEN
    UPDATE raw_materials SET maintenance_kind = NULL, updated_at = now() WHERE id = v_petrol;
    INSERT INTO _nov_report(what, detail) VALUES ('Store PETROL item', 'no longer used by Maintenance (petrol is a money deposit)');
  END IF;

  SELECT id INTO v_oil FROM raw_materials WHERE factory_id = v_f AND upper(name) = 'ENGINE OIL (ERESKON)';
  IF v_oil IS NULL THEN
    v_oil := gen_random_uuid();
    INSERT INTO raw_materials (id, factory_id, name, unit, opening_stock, current_stock, unit_cost, current_value,
                               reorder_level, minimum_stock, approval_status, active, maintenance_kind)
    VALUES (v_oil, v_f, 'ENGINE OIL (ERESKON)', 'Litre', 0, 0, 3250, 0, 0, 0, 'approved', true, 'oil');
  ELSIF EXISTS (SELECT 1 FROM raw_material_movements WHERE material_id = v_oil) THEN
    RAISE EXCEPTION 'Nothing loaded: ENGINE OIL (ERESKON) already has Store lines -- tell Claude';
  END IF;

  -- ---- diesel (sections A1-A4)
  PERFORM pg_temp._nov_move(v_big, 'opening_balance', 3000, 0, v_ref, 'Opening stock, November 2026 maintenance report',
                            '2026-11-01 07:00:00+01');
  FOR r IN SELECT * FROM (VALUES
      (1, 2, 0::numeric, 300::numeric, 564000::numeric, '600KVA'),
      (2, 3, 0::numeric, 350::numeric, 658000::numeric, '600KVA'),
      (3, 3, 0::numeric, 200::numeric, 376000::numeric, '55KVA'),
      (4, 4, 0::numeric, 300::numeric, 564000::numeric, '600KVA'),
      (5, 5, 0::numeric, 300::numeric, 564000::numeric, '600KVA'),
      (6, 6, 0::numeric, 300::numeric, 564000::numeric, '600KVA'),
      (7, 7, 0::numeric, 300::numeric, 564000::numeric, '600KVA'),
      (8, 8, 0::numeric, 250::numeric, 470000::numeric, '600KVA'),
      (9, 9, 0::numeric, 250::numeric, 470000::numeric, '600KVA'),
      (10, 10, 0::numeric, 200::numeric, 376000::numeric, '55KVA'),
      (11, 10, 4750::numeric, 400::numeric, 746000::numeric, '600KVA'),
      (12, 11, 0::numeric, 400::numeric, 736000::numeric, '600KVA'),
      (13, 12, 0::numeric, 300::numeric, 564000::numeric, '600KVA'),
      (14, 13, 0::numeric, 350::numeric, 658000::numeric, '600KVA'),
      (15, 14, 0::numeric, 350::numeric, 658000::numeric, '600KVA'),
      (16, 16, 0::numeric, 350::numeric, 658000::numeric, '600KVA'),
      (17, 17, 0::numeric, 350::numeric, 658000::numeric, '600KVA'),
      (18, 18, 0::numeric, 350::numeric, 658000::numeric, '600KVA'),
      (19, 19, 0::numeric, 350::numeric, 658000::numeric, '600KVA'),
      (20, 20, 0::numeric, 200::numeric, 376000::numeric, '55KVA'),
      (21, 20, 0::numeric, 350::numeric, 658000::numeric, '600KVA'),
      (22, 21, 0::numeric, 350::numeric, 658000::numeric, '600KVA'),
      (23, 23, 0::numeric, 200::numeric, 376000::numeric, '600KVA'),
      (24, 24, 0::numeric, 200::numeric, 376000::numeric, '600KVA'),
      (25, 25, 5000::numeric, 500::numeric, 940000::numeric, '600KVA'),
      (26, 25, 0::numeric, 200::numeric, 368000::numeric, '55KVA'),
      (27, 26, 0::numeric, 400::numeric, 736000::numeric, '600KVA'),
      (28, 27, 0::numeric, 350::numeric, 644000::numeric, '600KVA'),
      (29, 28, 0::numeric, 200::numeric, 368000::numeric, '55KVA'),
      (30, 28, 0::numeric, 350::numeric, 644000::numeric, '600KVA'),
      (31, 30, 0::numeric, 200::numeric, 368000::numeric, '55KVA'),
      (32, 30, 0::numeric, 400::numeric, 736000::numeric, '600KVA')
    ) AS t(ord, day, newq, litres, naira, gen) ORDER BY ord LOOP
    v_seq := v_seq + 1;
    IF r.newq > 0 THEN
      PERFORM pg_temp._nov_move(v_big, 'received', r.newq, CASE WHEN r.day < 20 THEN 1880 ELSE 1840 END,
                                CASE WHEN r.day < 20 THEN '1602' ELSE '1601' END,
                                'Bought (Maintenance) -- receipt ' || CASE WHEN r.day < 20 THEN '1602' ELSE '1601' END
                                || ' -- N' || (r.newq * CASE WHEN r.day < 20 THEN 1880 ELSE 1840 END)::text,
                                pg_temp._nov_at(r.day, v_seq));
      v_seq := v_seq + 1;
    END IF;
    v_n := v_n + 1;
    v_mv := pg_temp._nov_move(v_big, 'issued', r.litres, 0, 'NOV26-' || lpad(v_n::text, 4, '0'),
                              'Maintenance: ' || r.gen || ' GEN -- November 2026 report', pg_temp._nov_at(r.day, v_seq));
    PERFORM pg_temp._nov_exp(v_f, v_n, r.day, 'FUEL', 'DIESEL', r.naira, NULL, r.gen || ' GEN', 'M.O', 'fuel', NULL,
                             r.litres, round(r.naira / r.litres, 2), v_big, v_mv);
  END LOOP;
  -- small tank: 250 L of receipt 1602 on 15 Nov, used the same day on the 55KVA
  PERFORM pg_temp._nov_move(v_small, 'received', 250, 1880, '1602',
                            'Bought (Maintenance) -- receipt 1602 (small tank share) -- N470000', pg_temp._nov_at(15, 0));
  v_n := v_n + 1;
  v_mv := pg_temp._nov_move(v_small, 'issued', 250, 0, 'NOV26-' || lpad(v_n::text, 4, '0'),
                            'Maintenance: 55KVA GEN -- November 2026 report', pg_temp._nov_at(15, 1));
  PERFORM pg_temp._nov_exp(v_f, v_n, 15, 'FUEL', 'DIESEL', 470000, NULL, '55KVA GEN', 'M.O', 'fuel', NULL,
                           250, 1880, v_small, v_mv);
  INSERT INTO _nov_report(what, detail)
  VALUES ('Diesel big tank (600KVA)', 'opening 3,000 + bought 9,750 - used 9,850 = ' || trim_scale((SELECT current_stock FROM raw_materials WHERE id = v_big)) || ' L'),
         ('Diesel small tank (55KVA)', 'bought 250 - used 250 = ' || trim_scale((SELECT current_stock FROM raw_materials WHERE id = v_small)) || ' L');

  -- ---- engine oil (sections C2-C4)
  PERFORM pg_temp._nov_move(v_oil, 'opening_balance', 64, 3250, v_ref, 'Opening stock, November 2026 maintenance report',
                            '2026-11-01 07:00:00+01');
  PERFORM pg_temp._nov_move(v_oil, 'received', 605, 3250, v_ref, 'Bought (Maintenance) -- new stock, November 2026 report',
                            '2026-11-01 07:05:00+01');
  v_seq := 0;
  FOR r IN SELECT * FROM (VALUES
      (1, '650KVA OLD GEN', 'PAUL'::text, 5::numeric, 3250::numeric, 16250::numeric, 'TOP UP'),
      (2, '55KVA GEN', 'PAUL'::text, 5::numeric, 3250::numeric, 16250::numeric, 'TOP UP'),
      (3, 'COMPRESSOR', 'PAUL'::text, 50::numeric, NULL::numeric, 0::numeric, 'SERVICE'),
      (4, '600KVA GEN', NULL::text, 70::numeric, 3250::numeric, 227500::numeric, 'SERVICE'),
      (5, 'BWR 174 XB', 'OBINNA'::text, 9::numeric, 3250::numeric, 29250::numeric, 'SERVICING'),
      (6, 'GWA 611 XS', 'ISAIAH'::text, 9::numeric, 3250::numeric, 29250::numeric, 'SERVICING'),
      (7, 'YAB 133 XC', 'SUNDAY'::text, 5::numeric, 3250::numeric, 16250::numeric, 'SERVICING'),
      (8, 'ABC 443 AU', 'PETER'::text, 5::numeric, 3250::numeric, 16250::numeric, 'SERVICING'),
      (9, 'GWA 90A XF', 'ABRAHAM'::text, 5::numeric, 3250::numeric, 16250::numeric, 'SERVICING'),
      (10, 'GWA 90C XF', 'CHRISTOPHER'::text, 5::numeric, 3250::numeric, 16250::numeric, 'SERVICING'),
      (11, 'GWA 91 XB', 'USMAN'::text, 9::numeric, 3250::numeric, 29250::numeric, 'SERVICING'),
      (12, 'LEM 355 TK', 'OFFICIAL'::text, 5::numeric, 3250::numeric, 16250::numeric, 'SERVICING')
    ) AS t(ord, forx, officer, litres, rate, naira, purpose) ORDER BY ord LOOP
    v_seq := v_seq + 1; v_n := v_n + 1;
    v_id := NULLIF(v_veh->>r.forx, '')::uuid;
    v_mv := pg_temp._nov_move(v_oil, 'issued', r.litres, 0, 'NOV26-' || lpad(v_n::text, 4, '0'),
                              'Maintenance: ' || r.forx || COALESCE(' (' || r.officer || ')', '') || ' -- ' || r.purpose,
                              pg_temp._nov_at(30, v_seq));
    PERFORM pg_temp._nov_exp(v_f, v_n, 30, 'ENGINE OIL', r.purpose, r.naira, v_id, r.forx, r.officer, 'oil', NULL,
                             r.litres, r.rate, v_oil, v_mv);
  END LOOP;
  UPDATE raw_materials SET current_value = current_stock * COALESCE(unit_cost, 0), updated_at = now()
   WHERE id IN (v_big, v_small, v_oil);
  INSERT INTO _nov_report(what, detail)
  VALUES ('Engine oil (Ereskon)', 'opening 64 + new 605 - used 182 = ' || trim_scale((SELECT current_stock FROM raw_materials WHERE id = v_oil)) || ' L');

  -- ---- petrol (sections B1-B3)
  INSERT INTO maintenance_petrol_money(factory_id, entry_date, kind, amount, reference, notes, recorded_by_name) VALUES
    (v_f, '2026-11-01', 'bf', -750549, v_ref, 'Opening balance, November 2026 maintenance report', 'November 2026 maintenance report'),
    (v_f, '2026-11-03', 'deposit', 3000000, v_ref, 'Fuel deposit', 'November 2026 maintenance report'),
    (v_f, '2026-11-25', 'deposit', 4000000, v_ref, 'Fuel deposit', 'November 2026 maintenance report'),
    (v_f, '2026-12-01', 'bf', 2621163, v_ref, 'Balance carried to December (November 2026 report)', 'November 2026 maintenance report')
  ON CONFLICT DO NOTHING;
  FOR r IN SELECT * FROM (VALUES
      (1, 1, 'COROLLA', 'LEM 355 TK', 30::numeric, 39750::numeric),
      (2, 4, 'PETER', 'GWA 611 XS', 40::numeric, 53000::numeric),
      (3, 4, 'ABRAHAM', 'GWA 90A XF', 30::numeric, 39750::numeric),
      (4, 4, 'SUNDAY', 'YAB 133 XC', 30::numeric, 39750::numeric),
      (5, 4, 'AKORO', 'AKORO (PAINTING)', 30::numeric, 39750::numeric),
      (6, 5, 'ABRAHAM', 'GWA 90A XF', 30::numeric, 39750::numeric),
      (7, 5, 'SUNDAY', 'YAB 133 XC', 15::numeric, 19888::numeric),
      (8, 6, 'OBINNA', 'BWR 174 XB', 70::numeric, 92750::numeric),
      (9, 6, 'ABRAHAM', 'GWA 90A XF', 75::numeric, 99375::numeric),
      (10, 6, 'PETER', 'GWA 611 XS', 105::numeric, 139125::numeric),
      (11, 6, 'SUNDAY', 'YAB 133 XC', 60::numeric, 81500::numeric),
      (12, 8, 'CHRISTO', 'GWA 90C XF', 60::numeric, 79500::numeric),
      (13, 12, 'SUNDAY', 'YAB 133 XC', 15::numeric, 20120::numeric),
      (14, 6, 'CHRISTO', 'ABC 443 AU', 60::numeric, 80500::numeric),
      (15, 10, 'OBINNA', 'BWR 174 XB', 10::numeric, 18000::numeric),
      (16, 13, 'OBINNA', 'BWR 174 XB', 70::numeric, 92750::numeric),
      (17, 13, 'PETER', 'ABJ 675 XP', 60::numeric, 79500::numeric),
      (18, 13, 'ISAIAH', 'GWA 611 XS', 40::numeric, 53000::numeric),
      (19, 13, 'SUNDAY', 'YAB 133 XC', 60::numeric, 79500::numeric),
      (20, 13, 'CHRISTO', 'GWA 90C XF', 60::numeric, 79500::numeric),
      (21, 15, 'SUNDAY', 'YAB 133 XC', 60::numeric, 79500::numeric),
      (22, 18, 'ABRAHAM', 'GWA 90A XF', 90::numeric, 119250::numeric),
      (23, 17, 'SUNDAY', 'YAB 133 XC', 60::numeric, 79500::numeric),
      (24, 17, 'ISAIAH', 'GWA 611 XS', 80::numeric, 106000::numeric),
      (25, 18, 'CHRISTO', 'GWA 90C XF', 30::numeric, 39750::numeric),
      (26, 18, 'ABRAHAM', 'GWA 90A XF', 30::numeric, 39750::numeric),
      (27, 19, 'PETER', 'ABC 443 AU', 50::numeric, 66250::numeric),
      (28, 18, 'CHRISTO', 'GWA 90C XF', 30::numeric, 39750::numeric),
      (29, 18, 'ABRAHAM', 'GWA 90A XF', 30::numeric, 39750::numeric),
      (30, 19, 'PETER', 'ABC 443 AU', 10::numeric, 14000::numeric),
      (31, 19, 'OBINNA', 'BWR 174 XB', 10::numeric, 13250::numeric),
      (32, 19, 'SUNDAY', 'YAB 133 XC', 30::numeric, 39750::numeric),
      (33, 20, 'OBINNA', 'BWR 174 XB', 70::numeric, 91000::numeric),
      (34, 20, 'PETER', 'ABC 443 AU', 60::numeric, 78000::numeric),
      (35, 20, 'ABRAHAM', 'GWA 90A XF', 75::numeric, 97500::numeric),
      (36, 20, 'ISAIAH', 'GWA 611 XS', 100::numeric, 130000::numeric),
      (37, 20, 'CHRISTO', 'GWA 90C XF', 30::numeric, 39000::numeric),
      (38, 20, 'CHRISTO', 'GWA 90C XF', 30::numeric, 39000::numeric),
      (39, 20, 'SUNDAY', 'YAB 133 XC', 60::numeric, 78000::numeric),
      (40, 20, 'PETER', 'ABC 443 AU', 10::numeric, 14000::numeric),
      (41, 22, 'SUNDAY', 'YAB 133 XC', 60::numeric, 78000::numeric),
      (42, 24, 'SUNDAY', 'YAB 133 XC', 60::numeric, 39000::numeric),
      (43, 25, 'ISAIAH', 'GWA 611 XS', 40::numeric, 49600::numeric),
      (44, 25, 'SIENA', 'SIENA', NULL::numeric, 30000::numeric),
      (45, 25, 'PETER', 'ABC 443 AU', 40::numeric, 49600::numeric),
      (46, 25, 'OBINNA', 'BWR 174 XB', 20::numeric, 24800::numeric),
      (47, 25, 'ABRAHAM', 'GWA 90A XF', 20::numeric, 24800::numeric),
      (48, 26, 'OBED', 'ABJ 675 XP', 50::numeric, 62000::numeric),
      (49, 26, 'CHRISTO', 'GWA 90C XF', 30::numeric, 37200::numeric),
      (50, 26, 'ABRAHAM', 'GWA 90A XF', 15::numeric, 18600::numeric),
      (51, 26, 'SUNDAY', 'GWA 91 XB', 51.35::numeric, 63680::numeric),
      (52, 27, 'OBINNA', 'BWR 174 XB', 70::numeric, 86800::numeric),
      (53, 27, 'ISAIAH', 'GWA 611 XS', 120::numeric, 142800::numeric),
      (54, 27, 'PETER', 'ABC 443 AU', 60::numeric, 74400::numeric),
      (55, 27, 'ABRAHAM', 'GWA 90A XF', 90::numeric, 111600::numeric),
      (56, 27, 'SUNDAY', 'YAB 133 XC', 60::numeric, 74400::numeric),
      (57, 30, 'CHRIS', 'GWA 90C XF', 60::numeric, 74400::numeric),
      (58, 30, 'SUNDAY', 'YAB 133 XC', 30::numeric, 37850::numeric)
    ) AS t(ord, day, driver, plate, litres, naira) ORDER BY ord LOOP
    v_n := v_n + 1;
    v_id := NULLIF(v_veh->>r.plate, '')::uuid;
    PERFORM pg_temp._nov_exp(v_f, v_n, r.day, 'FUEL', 'PETROL', r.naira, v_id,
                             CASE WHEN v_id IS NULL THEN r.plate END, r.driver, 'petrol', NULL,
                             r.litres, CASE WHEN r.litres > 0 THEN round(r.naira / r.litres, 2) END, NULL, NULL);
  END LOOP;
  INSERT INTO _nov_report(what, detail)
  VALUES ('Petrol', 'b/f -750,549 + deposits 7,000,000 - fills 3,589,288; December opens at N2,621,163 (the sheet''s figure)');

  -- ---- vehicle maintenance (section E) and approved expenses by section (D)
  FOR r IN SELECT * FROM (VALUES
      (1, 'vehicles', 'BWR 174 XB', 2, 'FUEL FILTER USED', 2500::numeric),
      (2, 'vehicles', 'BWR 174 XB', 4, 'CHANGE OF POWER STIRING', 3500::numeric),
      (3, 'vehicles', 'BWR 174 XB', 4, 'PURCHASE OF ALTERNATOR BELT', 6000::numeric),
      (4, 'vehicles', 'BWR 174 XB', 4, 'PURCHASE OF ONE RELAY/FIX', 6000::numeric),
      (5, 'vehicles', 'BWR 174 XB', 4, 'REWIRE ON KICK ISSUES', 3000::numeric),
      (6, 'vehicles', 'BWR 174 XB', 4, 'EXUST WELDING', 5000::numeric),
      (7, 'vehicles', 'BWR 174 XB', 4, 'ONE HYDRAULIC', 2700::numeric),
      (8, 'vehicles', 'GWA 611 XS', 2, 'FUEL FILTER USED', 2500::numeric),
      (9, 'vehicles', 'GWA 611 XS', 2, 'STARTING SENSOR LOOSE AND FIX /ALT BELT', 12000::numeric),
      (10, 'vehicles', 'GWA 611 XS', 2, 'SECURING THE BUS AT NNPC ONE NIGHT', 2000::numeric),
      (11, 'vehicles', 'GWA 611 XS', 2, 'CHANGE OF ROLLER AND WATER PUMP', 7000::numeric),
      (12, 'vehicles', 'GWA 611 XS', 2, 'FIRS BOOKING', 4000::numeric),
      (13, 'vehicles', 'GWA 611 XS', 2, 'PANEL GENERAL WORK', 9000::numeric),
      (14, 'vehicles', 'GWA 611 XS', 2, 'CHANGE ISAIAH FUEL PUMP NOT NEW', 2000::numeric),
      (15, 'vehicles', 'ABC 443 AU', 2, 'FUEL FILTER USED', 1500::numeric),
      (16, 'vehicles', 'ABC 443 AU', 2, 'CAUTION STICKER', 1000::numeric),
      (17, 'vehicles', 'ABC 443 AU', 2, 'FOUR LONG THREAD PLUGS FOR ABC 443', 4000::numeric),
      (18, 'vehicles', 'ABC 443 AU', 2, 'MATERIALS FOR REINFORCING BUCKET (BUCKET WORK)', 635500::numeric),
      (19, 'vehicles', 'ABC 443 AU', 2, 'FIVE UBOLT', 45500::numeric),
      (20, 'vehicles', 'ABC 443 AU', 2, 'BRAINBOX DIAGNOSIS AT APO', 3200::numeric),
      (21, 'vehicles', 'ABC 443 AU', 2, 'TYRE SWAB', 1000::numeric),
      (22, 'vehicles', 'ABC 443 AU', 2, 'REBEAT OF CLUTCH PLATE', 10000::numeric),
      (23, 'vehicles', 'ABC 443 AU', 2, 'ONE BRAKE FLUID', 2700::numeric),
      (24, 'vehicles', 'ABC 443 AU', 2, 'UP/DOWN CLUTCH KIT', 5000::numeric),
      (25, 'vehicles', 'ABC 443 AU', 2, 'CONSTRUCT FOUR UBOLT TOP', 5000::numeric),
      (26, 'vehicles', 'GWA 90C XF', 2, 'FUEL FILTER USED', 1500::numeric),
      (27, 'vehicles', 'GWA 90C XF', 10, 'FABRICATE SIX UBOLT BASE/DRILLING', 10000::numeric),
      (28, 'vehicles', 'GWA 90C XF', 10, 'CAUTION STICKER', 1000::numeric),
      (29, 'vehicles', 'GWA 90C XF', 13, 'VEHICLE PAPER RENEWAL', 19250::numeric),
      (30, 'vehicles', 'GWA 90C XF', 13, 'REWIRE AREA 1 WHIPPER WIRING BURNT', 10000::numeric),
      (31, 'vehicles', 'GWA 90C XF', 13, 'MATERIALS FOR REINFORCING BUCKET (BUCKET WORK)', 635500::numeric),
      (32, 'vehicles', 'GWA 90C XF', 13, 'SIDE MIRROR BOOKING', 4000::numeric),
      (33, 'vehicles', 'YAB 133 XC', 2, 'FUEL FILTER USED', 1500::numeric),
      (34, 'vehicles', 'YAB 133 XC', 10, 'TYRE PATCH', 2000::numeric),
      (35, 'vehicles', 'YAB 133 XC', 10, 'PURCHASE ONE SIDE MIRROR', 3000::numeric),
      (36, 'vehicles', 'YAB 133 XC', 10, 'CAUTION STICKER', 1000::numeric),
      (37, 'vehicles', 'YAB 133 XC', 10, 'MATERIALS FOR REINFORCING BUCKET (BUCKET WORK)', 635500::numeric),
      (38, 'vehicles', 'YAB 133 XC', 10, 'FOUR UBOLTS', 38000::numeric),
      (39, 'vehicles', 'YAB 133 XC', 10, 'PATCH OF TYRE', 2000::numeric),
      (40, 'vehicles', 'YAB 133 XC', 10, 'ONE RADIATOR COVER', 1500::numeric),
      (41, 'vehicles', 'YAB 133 XC', 10, 'RUBBER FOR MASTER BRAKE', 1000::numeric),
      (42, 'vehicles', 'YAB 133 XC', 10, 'MECH PAY ON MASTER BRAKE', 10000::numeric),
      (43, 'vehicles', 'YAB 133 XC', 10, 'REWIRING HORN', 2000::numeric),
      (44, 'vehicles', 'GWA 90A XF', 2, 'FUEL FILTER USED', 1500::numeric),
      (45, 'vehicles', 'GWA 90A XF', 10, 'TWO CLUTCH POT KIT', 7000::numeric),
      (46, 'vehicles', 'GWA 90A XF', 13, 'VEHICLE PAPER RENEWAL', 19250::numeric),
      (47, 'vehicles', 'GWA 90A XF', 13, 'GEARBOX WORK ON ROAD', 1500::numeric),
      (48, 'vehicles', 'GWA 90A XF', 13, 'ONE DOWN CLUTCH KIT RUBBER', 3000::numeric),
      (49, 'vehicles', 'GWA 90A XF', 13, 'GEAR CLUTCH FORK PURCHASED', 15000::numeric),
      (50, 'vehicles', 'GWA 90A XF', 13, 'WELDING OF BRAKE PIPE', 3000::numeric),
      (51, 'vehicles', 'GWA 90A XF', 13, 'BRAKE AT TIPPER GARAGE', 10000::numeric),
      (52, 'vehicles', 'GWA 90A XF', 13, 'WELDING OF EXHAUST', 5000::numeric),
      (53, 'vehicles', 'GWA 90A XF', 13, 'MECH/WELDER ON CLUTCH ISSUES', 10500::numeric),
      (54, 'vehicles', 'GWA 90A XF', 13, 'WELD GEAR PIPE SECOND SIDE', 5000::numeric),
      (55, 'vehicles', 'GWA 90A XF', 13, 'KIT AND FIXING AT TIPPER', 4000::numeric),
      (56, 'vehicles', 'GWA 90A XF', 13, 'ONE UP KIT', 3000::numeric),
      (57, 'vehicles', 'GWA 90A XF', 13, 'MECH PAY ON CLUTCH UP/DOWN ADJUSTMENT', 6000::numeric),
      (58, 'vehicles', 'GWA 90A XF', 13, 'REWIRE WORK AT AREA 2', 6000::numeric),
      (59, 'vehicles', 'GWA 90A XF', 13, 'BELT FIXING AT DUNAMIS', 4000::numeric),
      (60, 'vehicles', 'ABJ 675 XP', 2, 'BRAKE PIPE PURCHASED', 2500::numeric),
      (61, 'vehicles', 'ABJ 675 XP', 2, 'ONE MASTER BRAKE', 28000::numeric),
      (62, 'vehicles', 'SIENA', 16, 'SECOND HAND TYRE', 6000::numeric),
      (63, 'vehicles', 'SIENA', 16, 'FIXING TYRE', 2000::numeric),
      (64, 'vehicles', 'SIENA', 16, 'LIFTING OF SIENA', 3000::numeric),
      (65, 'vehicles', 'SIENA', 16, 'PATCHING OF THE EXISTING TYRE', 5000::numeric),
      (66, 'vehicles', 'SIENA', 16, 'PUMPING THE EXISTING TYRE', 500::numeric),
      (67, 'vehicles', 'GWA 91 XB', 2, 'FUEL FILTER USED', 2500::numeric),
      (68, 'vehicles', 'GWA 91 XB', 4, 'REWIRE WORK INJECTOR/FUSE/PLUGS/PUMP', 10000::numeric),
      (69, 'vehicles', 'GWA 91 XB', 4, 'PURCHASED SIDE MIRROR/LABOUR', 4000::numeric),
      (70, 'vehicles', 'GWA 91 XB', 4, 'EXHAUST REPAIR', 4000::numeric),
      (71, 'vehicles', 'GWA 91 XB', 4, 'TWO EXHAUST GASKET', 3000::numeric),
      (72, 'vehicles', 'GWA 91 XB', 4, 'SIX FUEL CLIP', 900::numeric),
      (73, 'vehicles', 'GWA 91 XB', 4, 'SIDE MIRROR/LABOUR', 4000::numeric),
      (74, 'blowing', NULL::text, 2, 'TUNER WORK ON MOTOR', 5000::numeric),
      (75, 'blowing', NULL::text, 5, 'FOUR NUT/WASHER', 2000::numeric),
      (76, 'blowing', NULL::text, 5, 'ONE FUSE FOR SAM', 1000::numeric),
      (77, 'blowing', NULL::text, 5, 'ONE NUT FOR BOSAN', 1000::numeric),
      (78, 'blowing', NULL::text, 5, 'THREE 19 BOLT/NUT FOR BOSAN', 3000::numeric),
      (79, 'blowing', NULL::text, 5, 'NIPPLE BASE', 500::numeric),
      (80, 'blowing', NULL::text, 6, 'MONTHLY COMPRESSOR SERVICE', 10000::numeric),
      (81, 'blowing', NULL::text, 12, 'TUNER RETHREAD/BOLT', 4000::numeric),
      (82, 'blowing', NULL::text, 14, 'WELDING SUSPENDED PIPE', 1000::numeric),
      (83, 'blowing', NULL::text, 26, 'WELDING SUSPENDED PIPE', 1000::numeric),
      (84, 'blowing', NULL::text, 27, 'TWO CAVITY PART TUNER WORK', 5000::numeric),
      (85, 'blowing', NULL::text, 30, 'COMPRESSOR SERVICE', 10000::numeric),
      (86, 'blowing', NULL::text, 30, 'SUSPENDED ROD FOR TWO CAVITY BLOWING', 9000::numeric),
      (87, 'blowing', NULL::text, 30, 'NUT/WASHER BY 24 32PCS', 5800::numeric),
      (88, 'bottle_line', NULL::text, 4, 'SEWING MIKE CONVEYOR MAT', 2500::numeric),
      (89, 'sachet_line', NULL::text, 17, 'SACHET MACHINE PARTS', 12500::numeric),
      (90, 'power', NULL::text, 30, '11KVA', 905312.4::numeric),
      (91, 'power', NULL::text, 30, '33KVA', 1275562.51::numeric),
      (92, 'general', NULL::text, 2, 'TWO PCS OF TWO POLE BREAKER', 20000::numeric),
      (93, 'general', NULL::text, 4, 'TWO IRON BRUSH FOR AKORO', 8000::numeric),
      (94, 'general', NULL::text, 4, 'PARTS TO FIX WELDING MACHINE', 15000::numeric),
      (95, 'general', NULL::text, 4, 'LABOUR ON WELDING MACHINE', 10000::numeric),
      (96, 'general', NULL::text, 4, 'SIDE MIRROR ON USMAN VEHICLE', 4000::numeric),
      (97, 'general', NULL::text, 4, 'REWINDER WORK ON NEW 600KVA GEN', 40000::numeric),
      (98, 'general', NULL::text, 4, 'ONE TESTER FOR MURPHY', 1500::numeric),
      (99, 'general', NULL::text, 4, 'REPAIR OF OLD WELDING MACHINE', 25000::numeric),
      (100, 'general', NULL::text, 4, 'BENDING OF DYNA PLATES', 5000::numeric),
      (101, 'general', NULL::text, 4, 'SEWING OF MIKE CONVEYOR MAT', 2500::numeric),
      (102, 'general', NULL::text, 5, 'OFFLOADING 690 PREFORMS', 13800::numeric),
      (103, 'general', NULL::text, 10, 'TWO BLUE SEAL BIGGEST SIZE VASELINE', 8000::numeric),
      (104, 'general', NULL::text, 17, 'NEW GEN PLUMBING WORK', 8000::numeric),
      (105, 'transport', NULL::text, 2, 'TP PAUL/AKORO TO TIPPER GARAGE', 1500::numeric),
      (106, 'transport', NULL::text, 2, 'BOSAN TP TO TIMBER', 1500::numeric),
      (107, 'transport', NULL::text, 4, 'TP FOR AKORO TO DEI DEI/JABI', 10000::numeric),
      (108, 'transport', NULL::text, 4, 'TP TO BUY EXHAUST GASKET USMAN', 1500::numeric),
      (109, 'transport', NULL::text, 5, 'TP FROM NNPC', 600::numeric),
      (110, 'transport', NULL::text, 5, 'TP TO BRING TRUCK TO FACTORY', 1000::numeric),
      (111, 'transport', NULL::text, 5, 'TP BOSAN TO BUY NUT', 1400::numeric),
      (112, 'transport', NULL::text, 5, 'TP FOR AKORO TO DEI DEI/JABI', 10000::numeric),
      (113, 'transport', NULL::text, 5, 'TP TO BRING DYNA BUCKET PLATES', 5000::numeric),
      (114, 'transport', NULL::text, 5, 'DISPATCH ON NEW WELDING MACHINE', 10000::numeric),
      (115, 'transport', NULL::text, 5, 'TP TO BUY EXHAUST GASKET USMAN', 1500::numeric),
      (116, 'transport', NULL::text, 5, 'TP TO BUY UBOLT', 1500::numeric),
      (117, 'transport', NULL::text, 6, 'TP BY JUBRIN/PAUL ON AB JOB/ZUBA/LUGBE', 5000::numeric),
      (118, 'transport', NULL::text, 6, 'TP TWICE TO CHANGE BATTERY', 2800::numeric),
      (119, 'transport', NULL::text, 6, 'TP TO ZUBA TO BUY CLUTCH FORK', 4400::numeric),
      (120, 'transport', NULL::text, 6, 'TP TO GO AND FIX CLUTCH FORK', 1000::numeric),
      (121, 'transport', NULL::text, 9, 'TP TO PATCH AMEH TYRE', 600::numeric),
      (122, 'transport', NULL::text, 10, 'TP TO BUY CLUTCH POT KITS', 1000::numeric),
      (123, 'transport', NULL::text, 10, 'TP TO WORK ON SIDE MIRROR', 1200::numeric),
      (124, 'transport', NULL::text, 10, 'TP TO TUNER', 1500::numeric),
      (125, 'transport', NULL::text, 10, 'TP TO RENEW VEHICLE PAPERS', 1000::numeric),
      (126, 'transport', NULL::text, 10, 'TP TO AKORO TO FIX EZRA BUS', 2000::numeric),
      (127, 'transport', NULL::text, 10, 'TP TO NNPC TO WORK ON EZRA BUS', 1000::numeric),
      (128, 'transport', NULL::text, 16, 'TP ON SIENA FIXING', 1700::numeric),
      (129, 'transport', NULL::text, 16, 'BOSAN TP ON 3 CAVITY WORK', 1500::numeric),
      (130, 'transport', NULL::text, 16, 'TP TO PANEL ON ABRAHAM BRAKE PIPE', 500::numeric),
      (131, 'transport', NULL::text, 16, 'DISPATCH THAT BROUGHT JUG MACHINE PUMP', 7000::numeric),
      (132, 'transport', NULL::text, 16, 'TP TO BUY RELAY FOR OBI BUS', 2000::numeric),
      (133, 'transport', NULL::text, 18, 'ABRAHAM TP TO TIPPER GARAGE DAY 2', 7000::numeric),
      (134, 'transport', NULL::text, 18, 'TP TO SEARCH MASTER AT LUGBE', 2700::numeric),
      (135, 'transport', NULL::text, 18, 'TP TO ZUBA', 3500::numeric),
      (136, 'transport', NULL::text, 18, 'TP TO BUY UP KIT ABRAHAM', 1500::numeric),
      (137, 'transport', NULL::text, 21, 'TP TO TIPPER TWICE / TO BRING TOWING CHAIN', 3000::numeric),
      (138, 'transport', NULL::text, 21, 'MO TP TO ZUBA', 2500::numeric),
      (139, 'transport', NULL::text, 23, 'FOR SHOCK ABSORBER WAYBILL', 2500::numeric),
      (140, 'transport', NULL::text, 23, 'TP TO BUY BRAKE SEAL ON CHRIS', 1900::numeric),
      (141, 'transport', NULL::text, 24, 'TP TO ROAD SAFETY ON BOOKING', 1000::numeric),
      (142, 'transport', NULL::text, 24, 'TP FOR OBED TO KUBWA', 3000::numeric),
      (143, 'transport', NULL::text, 25, 'UBOLT PURCHASE TP', 1500::numeric),
      (144, 'transport', NULL::text, 26, 'TP TO BUY DYNA BELT', 1000::numeric),
      (145, 'transport', NULL::text, 26, 'TP TO FIX BELT AT DUNAMIS', 800::numeric),
      (146, 'transport', NULL::text, 26, 'TP TO FIX CLUTCH RUBBER', 2000::numeric),
      (147, 'transport', NULL::text, 28, 'TP FOR REBEATING', 1400::numeric),
      (148, 'transport', NULL::text, 30, 'TP TO BUY UBOLT', 1500::numeric),
      (149, 'transport', NULL::text, 30, 'TP TO BUY KIT', 1200::numeric),
      (150, 'transport', NULL::text, 30, 'TP FOR CHRISTOPHER ON SUNDAY', 1000::numeric),
      (151, 'transport', NULL::text, 30, 'TP TO TIMBER BY BOSS', 1500::numeric),
      (152, 'transport', NULL::text, 30, 'TP TO TAKE KICK STARTER TO OBINNA', 1000::numeric)
    ) AS t(ord, area, plate, day, descr, amount) ORDER BY ord LOOP
    v_n := v_n + 1;
    v_id := CASE WHEN r.plate IS NOT NULL THEN NULLIF(v_veh->>r.plate, '')::uuid END;
    PERFORM pg_temp._nov_exp(v_f, v_n, r.day,
                             CASE WHEN r.area = 'power' THEN 'NEPA' WHEN r.area = 'transport' THEN 'TRANSPORT'
                                  WHEN r.area = 'vehicles' THEN 'REPAIRS & SERVICES' ELSE 'APPROVED PURCHASES' END,
                             r.descr, r.amount, v_id, NULL, NULL,
                             CASE WHEN r.area = 'power' THEN 'electricity' WHEN r.area = 'vehicles' THEN 'repair' ELSE 'purchase' END,
                             r.area, NULL, NULL, NULL, NULL);
  END LOOP;
  INSERT INTO _nov_report(what, detail)
  SELECT 'November lines: ' || COALESCE(area, line_kind), count(*) || ' lines, N' || to_char(sum(amount), 'FM999,999,999.00')
    FROM maintenance_expenses WHERE factory_id = v_f AND receipt_ref = v_ref
   GROUP BY COALESCE(area, line_kind) ORDER BY 1;

  INSERT INTO audit_logs (user_id, factory_id, action, entity, entity_id, new_value)
  VALUES (NULL, v_f, 'maintenance_november_2026_loaded', 'maintenance_expenses', v_ref,
          jsonb_build_object('lines', v_n, 'source', 'Lugbe maintenance report November 2026'));
END $$;

NOTIFY pgrst, 'reload schema';

SELECT n AS "#", what AS "Item", detail AS "Result" FROM _nov_report ORDER BY n;
