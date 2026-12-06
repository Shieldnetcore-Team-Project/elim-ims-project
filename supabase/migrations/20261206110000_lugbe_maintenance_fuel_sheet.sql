-- ============================================================================
-- Lugbe Maintenance keeps the factory's monthly maintenance sheet
-- ----------------------------------------------------------------------------
-- User (2026-12-06), with the "Diesel purchase / consumption ... Summarised
-- maintenance report October 2024" sheet: "do a balance brought forward for
-- all these items in lugbe maintenance, so that any expenses logged will
-- start from the bbf from this record ... in lugbe store ... and also make
-- the system align with the record ... to enable maintenance record all
-- these expenses into the system". Chosen:
--   * the b/f goes into the Lugbe Store, from the sheet's closing figures,
--     dated 6 Dec 2026: Diesel Big Tank (600KVA) 2,250 L, Diesel Small Tank
--     (55KVA) 755 L, Engine Oil Classic 152 L, Engine Oil Rubia 130 L,
--     Rotwell Filling 1, Rotwell Clean 3, Rotwell Ink 0, Bizacode Top Up 1,
--     Bizacode Ink 1; Petrol kept at 0 (bought and used the same day);
--   * a use logged in Maintenance (diesel into a generator, petrol into a
--     vehicle, engine oil, coding solvent) comes off the Lugbe Store at once;
--     fuel / oil bought comes in as a Store receipt;
--   * Maintenance records every part of the sheet: fuel & oil per vehicle or
--     generator, electricity, approved purchases, repairs & services, and any
--     other expense (the existing Expenses tab); the app prints the month.
--
-- raw_materials.maintenance_kind ('fuel' / 'oil' / 'solvent') marks the
-- Store items Maintenance draws on (set here for Lugbe's).
-- maintenance_expenses gains: asset_name (generator / "TOP UP" / other, when
-- not a vehicle), material_id + movement_id (the Store item and the Store
-- ledger line of a use), approved_by_text, paid_by_text, details (jsonb:
-- electricity figures), line kinds oil / solvent / purchase / repair /
-- electricity. A Store use may carry no money (solvent): amount 0 allowed
-- only on Store-use lines.
-- Removing a use (delete) gives the stock back to the Store.
-- Needs the maintenance migrations of 20261120-20261125 (already run).
-- Safe to run again. Shows a result table.
-- ============================================================================

-- ---------------------------------------------------------------- columns
ALTER TABLE public.raw_materials ADD COLUMN IF NOT EXISTS maintenance_kind text;
ALTER TABLE public.raw_materials DROP CONSTRAINT IF EXISTS raw_materials_maintenance_kind_chk;
ALTER TABLE public.raw_materials ADD CONSTRAINT raw_materials_maintenance_kind_chk
  CHECK (maintenance_kind IS NULL OR maintenance_kind IN ('fuel', 'oil', 'solvent'));

ALTER TABLE public.maintenance_expenses
  ADD COLUMN IF NOT EXISTS asset_name text,
  ADD COLUMN IF NOT EXISTS material_id uuid REFERENCES public.raw_materials(id) ON DELETE SET NULL,
  ADD COLUMN IF NOT EXISTS movement_id uuid REFERENCES public.raw_material_movements(id) ON DELETE SET NULL,
  ADD COLUMN IF NOT EXISTS approved_by_text text,
  ADD COLUMN IF NOT EXISTS paid_by_text text,
  ADD COLUMN IF NOT EXISTS details jsonb;

ALTER TABLE public.maintenance_expenses DROP CONSTRAINT IF EXISTS maintenance_expenses_line_kind_chk;
ALTER TABLE public.maintenance_expenses ADD CONSTRAINT maintenance_expenses_line_kind_chk
  CHECK (line_kind IS NULL OR line_kind IN ('part', 'fuel', 'oil', 'solvent', 'purchase', 'repair', 'electricity'));

-- amount > 0, except a Store use (solvent may have no price).
DO $$
DECLARE c text;
BEGIN
  FOR c IN SELECT conname FROM pg_constraint
            WHERE conrelid = 'public.maintenance_expenses'::regclass AND contype = 'c'
              AND pg_get_constraintdef(oid) ~ 'amount > ' LOOP
    EXECUTE format('ALTER TABLE public.maintenance_expenses DROP CONSTRAINT %I', c);
  END LOOP;
END $$;
ALTER TABLE public.maintenance_expenses ADD CONSTRAINT maintenance_expenses_amount_chk
  CHECK (amount > 0 OR (amount = 0 AND material_id IS NOT NULL));

CREATE INDEX IF NOT EXISTS maintenance_expenses_material_idx
  ON public.maintenance_expenses(material_id) WHERE material_id IS NOT NULL;

-- ---------------------------------------------------------------- helpers
CREATE OR REPLACE FUNCTION public._maintenance_reader(p_user uuid)
RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public AS $$
  SELECT public.has_permission(p_user, 'logistics'::module_key, 'read'::action_key)
      OR public.has_permission(p_user, 'raw-materials'::module_key, 'read'::action_key)
      OR public.is_requisition_accounts(p_user);
$$;
REVOKE ALL ON FUNCTION public._maintenance_reader(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public._maintenance_reader(uuid) TO authenticated;

-- A day's Store line at midday Lagos (today: now), so the Store Report puts
-- it on that day.
CREATE OR REPLACE FUNCTION public._maintenance_at(p_day date)
RETURNS timestamptz LANGUAGE sql STABLE AS $$
  SELECT CASE WHEN p_day IS NULL OR p_day >= (now() AT TIME ZONE 'Africa/Lagos')::date THEN now()
              ELSE (p_day::timestamp + time '12:00') AT TIME ZONE 'Africa/Lagos' END;
$$;

-- Give back the Store stock of a use and remove its ledger line.
CREATE OR REPLACE FUNCTION public._maintenance_undo_use(p_movement uuid)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE v raw_material_movements%ROWTYPE;
BEGIN
  IF p_movement IS NULL THEN RETURN; END IF;
  SELECT * INTO v FROM raw_material_movements WHERE id = p_movement;
  IF NOT FOUND THEN RETURN; END IF;
  UPDATE raw_materials
     SET current_stock = current_stock + v.quantity,
         current_value = current_value + v.quantity * COALESCE(v.unit_cost, 0),
         updated_at = now()
   WHERE id = v.material_id;
  DELETE FROM raw_material_movements WHERE id = p_movement;
END;
$$;
REVOKE ALL ON FUNCTION public._maintenance_undo_use(uuid) FROM PUBLIC, anon, authenticated;

-- Deleting a use (delete_maintenance_expense) gives the stock back.
CREATE OR REPLACE FUNCTION public._maintenance_expense_deleted()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
BEGIN
  PERFORM public._maintenance_undo_use(OLD.movement_id);
  RETURN OLD;
END;
$$;
DROP TRIGGER IF EXISTS trg_maintenance_expense_deleted ON public.maintenance_expenses;
CREATE TRIGGER trg_maintenance_expense_deleted AFTER DELETE ON public.maintenance_expenses
  FOR EACH ROW WHEN (OLD.movement_id IS NOT NULL)
  EXECUTE FUNCTION public._maintenance_expense_deleted();

-- ---------------------------------------------------------------- Store uses
-- payload: { id?, factory_id, material_id, expense_date, vehicle_id?,
--   asset_name?, driver_name?, quantity, unit_price?, amount?, description? }
-- The amount is as typed (the sheet's totals are not always litres x rate);
-- left empty it is litres x rate.
CREATE OR REPLACE FUNCTION public.save_maintenance_stock_use(payload jsonb)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE
  v_uid uuid := auth.uid();
  v_id uuid := NULLIF(payload->>'id', '')::uuid;
  v_factory uuid := NULLIF(payload->>'factory_id', '')::uuid;
  v_mat uuid := NULLIF(payload->>'material_id', '')::uuid;
  v_date date := COALESCE(NULLIF(payload->>'expense_date', '')::date, (now() AT TIME ZONE 'Africa/Lagos')::date);
  v_vehicle uuid := NULLIF(payload->>'vehicle_id', '')::uuid;
  v_asset text := NULLIF(upper(btrim(COALESCE(payload->>'asset_name', ''))), '');
  v_driver text := NULLIF(btrim(COALESCE(payload->>'driver_name', '')), '');
  v_qty numeric := NULLIF(payload->>'quantity', '')::numeric;
  v_rate numeric := NULLIF(payload->>'unit_price', '')::numeric;
  v_amount numeric := NULLIF(payload->>'amount', '')::numeric;
  v_desc text := NULLIF(btrim(COALESCE(payload->>'description', '')), '');
  v_name text := (SELECT COALESCE(NULLIF(full_name, ''), email) FROM profiles WHERE id = auth.uid());
  v_m raw_materials%ROWTYPE;
  v_old maintenance_expenses%ROWTYPE;
  v_mv uuid;
  v_number text;
  v_cat text;
  v_for text;
BEGIN
  IF v_factory IS NULL THEN RAISE EXCEPTION 'factory_id required'; END IF;
  IF v_id IS NULL AND NOT public.has_permission(v_uid, 'logistics'::module_key, 'create'::action_key) THEN
    RAISE EXCEPTION 'Insufficient permissions';
  END IF;
  IF v_id IS NOT NULL AND NOT public.has_permission(v_uid, 'logistics'::module_key, 'edit'::action_key) THEN
    RAISE EXCEPTION 'Insufficient permissions';
  END IF;
  IF v_qty IS NULL OR v_qty <= 0 THEN RAISE EXCEPTION 'Enter the quantity used'; END IF;
  IF v_date > (now() AT TIME ZONE 'Africa/Lagos')::date THEN RAISE EXCEPTION 'The date cannot be in the future'; END IF;
  IF v_vehicle IS NULL AND v_asset IS NULL THEN RAISE EXCEPTION 'Pick the vehicle or type the generator / what it was for'; END IF;
  IF v_vehicle IS NOT NULL AND NOT EXISTS (SELECT 1 FROM vehicles WHERE id = v_vehicle AND factory_id = v_factory) THEN
    RAISE EXCEPTION 'That vehicle is not in this factory';
  END IF;
  v_amount := COALESCE(v_amount, round(v_qty * COALESCE(v_rate, 0), 2));
  IF v_amount < 0 THEN RAISE EXCEPTION 'The amount cannot be below 0'; END IF;

  IF v_id IS NOT NULL THEN
    SELECT * INTO v_old FROM maintenance_expenses WHERE id = v_id AND factory_id = v_factory FOR UPDATE;
    IF NOT FOUND THEN RAISE EXCEPTION 'Entry not found'; END IF;
    IF v_old.approval_status = 'approved' THEN RAISE EXCEPTION 'Approved maintenance expenses cannot be edited'; END IF;
    -- The old use goes back first; the corrected one comes off below.
    PERFORM public._maintenance_undo_use(v_old.movement_id);
  END IF;

  SELECT * INTO v_m FROM raw_materials WHERE id = v_mat AND factory_id = v_factory FOR UPDATE;
  IF NOT FOUND OR v_m.maintenance_kind IS NULL THEN RAISE EXCEPTION 'Pick the diesel, petrol, oil or solvent item'; END IF;
  IF v_m.current_stock < v_qty THEN
    RAISE EXCEPTION 'Only % % of % in the Store', trim_scale(v_m.current_stock), COALESCE(v_m.unit, ''), v_m.name;
  END IF;
  IF v_amount = 0 AND v_m.maintenance_kind <> 'solvent' THEN RAISE EXCEPTION 'Enter the rate or the amount'; END IF;

  v_cat := CASE v_m.maintenance_kind WHEN 'fuel' THEN 'FUEL' WHEN 'oil' THEN 'ENGINE OIL' ELSE 'CODING SOLVENT' END;
  v_for := COALESCE((SELECT plate_number FROM vehicles WHERE id = v_vehicle), v_asset);
  v_number := COALESCE(v_old.expense_number, public.next_maintenance_expense_number(v_factory));

  INSERT INTO raw_material_movements(factory_id, material_id, movement_type, quantity, unit_cost, reference, reason,
                                     user_id, quantity_before, quantity_after, created_at)
  VALUES (v_factory, v_m.id, 'issued', v_qty, COALESCE(v_m.unit_cost, 0), v_number,
          'Maintenance: ' || v_for || COALESCE(' (' || v_driver || ')', '') || COALESCE(' -- ' || v_desc, ''),
          v_uid, v_m.current_stock, v_m.current_stock - v_qty, public._maintenance_at(v_date))
  RETURNING id INTO v_mv;
  UPDATE raw_materials
     SET current_stock = current_stock - v_qty,
         current_value = GREATEST(current_value - v_qty * COALESCE(unit_cost, 0), 0),
         updated_at = now()
   WHERE id = v_m.id;

  IF v_id IS NULL THEN
    INSERT INTO maintenance_expenses(factory_id, expense_number, expense_date, category, description, amount,
                                     vehicle_id, asset_name, driver_name, line_kind, quantity, unit_price,
                                     material_id, movement_id, recorded_by, recorded_by_name)
    VALUES (v_factory, v_number, v_date, v_cat, v_desc, v_amount,
            v_vehicle, CASE WHEN v_vehicle IS NULL THEN v_asset END, v_driver,
            CASE v_m.maintenance_kind WHEN 'fuel' THEN 'fuel' WHEN 'oil' THEN 'oil' ELSE 'solvent' END,
            v_qty, v_rate, v_m.id, v_mv, v_uid, v_name)
    RETURNING id INTO v_id;
  ELSE
    UPDATE maintenance_expenses
       SET expense_date = v_date, category = v_cat, description = v_desc, amount = v_amount,
           vehicle_id = v_vehicle, asset_name = CASE WHEN v_vehicle IS NULL THEN v_asset END, driver_name = v_driver,
           line_kind = CASE v_m.maintenance_kind WHEN 'fuel' THEN 'fuel' WHEN 'oil' THEN 'oil' ELSE 'solvent' END,
           quantity = v_qty, unit_price = v_rate, material_id = v_m.id, movement_id = v_mv,
           updated_by_name = v_name, updated_at = now()
     WHERE id = v_id;
  END IF;

  INSERT INTO audit_logs(user_id, factory_id, action, entity, entity_id, new_value)
  VALUES (v_uid, v_factory, CASE WHEN v_old.id IS NULL THEN 'maintenance_stock_use' ELSE 'maintenance_stock_use_corrected' END,
          'maintenance_expenses', v_id::text,
          jsonb_build_object('material', v_m.name, 'quantity', v_qty, 'rate', v_rate, 'amount', v_amount,
                             'for', v_for, 'date', v_date, 'store_after', v_m.current_stock - v_qty));
  RETURN jsonb_build_object('id', v_id, 'expense_number', v_number, 'store_after', v_m.current_stock - v_qty);
END;
$$;
REVOKE ALL ON FUNCTION public.save_maintenance_stock_use(jsonb) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.save_maintenance_stock_use(jsonb) TO authenticated;

-- ---------------------------------------------------------------- Store receipts
-- Diesel / petrol / oil / solvent bought: into the Store at once.
-- payload: { factory_id, material_id, date, quantity, unit_price?, amount?, receipt_no?, supplier? }
CREATE OR REPLACE FUNCTION public.maintenance_receive_stock(payload jsonb)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE
  v_uid uuid := auth.uid();
  v_factory uuid := NULLIF(payload->>'factory_id', '')::uuid;
  v_mat uuid := NULLIF(payload->>'material_id', '')::uuid;
  v_date date := COALESCE(NULLIF(payload->>'date', '')::date, (now() AT TIME ZONE 'Africa/Lagos')::date);
  v_qty numeric := NULLIF(payload->>'quantity', '')::numeric;
  v_rate numeric := NULLIF(payload->>'unit_price', '')::numeric;
  v_amount numeric := NULLIF(payload->>'amount', '')::numeric;
  v_receipt text := NULLIF(btrim(COALESCE(payload->>'receipt_no', '')), '');
  v_supplier text := NULLIF(btrim(COALESCE(payload->>'supplier', '')), '');
  v_m raw_materials%ROWTYPE;
  v_cost numeric;
  v_ref text;
  v_id uuid;
BEGIN
  IF NOT (public.has_permission(v_uid, 'logistics'::module_key, 'create'::action_key)
          OR public.has_permission(v_uid, 'raw-materials'::module_key, 'create'::action_key)) THEN
    RAISE EXCEPTION 'Insufficient permissions';
  END IF;
  IF v_qty IS NULL OR v_qty <= 0 THEN RAISE EXCEPTION 'Enter the quantity bought'; END IF;
  IF v_date > (now() AT TIME ZONE 'Africa/Lagos')::date THEN RAISE EXCEPTION 'The date cannot be in the future'; END IF;
  SELECT * INTO v_m FROM raw_materials WHERE id = v_mat AND factory_id = v_factory FOR UPDATE;
  IF NOT FOUND OR v_m.maintenance_kind IS NULL THEN RAISE EXCEPTION 'Pick the diesel, petrol, oil or solvent item'; END IF;

  v_amount := COALESCE(v_amount, round(v_qty * COALESCE(v_rate, 0), 2));
  v_cost := CASE WHEN v_amount > 0 THEN round(v_amount / v_qty, 4) ELSE COALESCE(v_rate, v_m.unit_cost, 0) END;
  v_ref := COALESCE(v_receipt, 'MRS-' || to_char(now(), 'YYYYMMDDHH24MISS'));

  INSERT INTO raw_material_movements(factory_id, material_id, movement_type, quantity, unit_cost, reference, reason,
                                     user_id, quantity_before, quantity_after, created_at)
  VALUES (v_factory, v_m.id, 'received', v_qty, v_cost, v_ref,
          'Bought (Maintenance)' || COALESCE(' from ' || v_supplier, '') || COALESCE(' -- receipt ' || v_receipt, '')
          || ' -- N' || trim_scale(v_amount),
          v_uid, v_m.current_stock, v_m.current_stock + v_qty, public._maintenance_at(v_date))
  RETURNING id INTO v_id;
  UPDATE raw_materials
     SET current_stock = current_stock + v_qty,
         current_value = current_value + v_amount,
         unit_cost = v_cost,
         updated_at = now()
   WHERE id = v_m.id;

  INSERT INTO audit_logs(user_id, factory_id, action, entity, entity_id, new_value)
  VALUES (v_uid, v_factory, 'maintenance_receive_stock', 'raw_material_movements', v_id::text,
          jsonb_build_object('material', v_m.name, 'quantity', v_qty, 'rate', v_cost, 'amount', v_amount,
                             'supplier', v_supplier, 'receipt', v_receipt, 'date', v_date,
                             'store_after', v_m.current_stock + v_qty));
  RETURN jsonb_build_object('id', v_id, 'store_after', v_m.current_stock + v_qty);
END;
$$;
REVOKE ALL ON FUNCTION public.maintenance_receive_stock(jsonb) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.maintenance_receive_stock(jsonb) TO authenticated;

-- Remove a receipt entered by mistake (only while the Store still holds it).
CREATE OR REPLACE FUNCTION public.maintenance_remove_receipt(p_id uuid)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE
  v raw_material_movements%ROWTYPE;
  v_m raw_materials%ROWTYPE;
BEGIN
  IF NOT (public.has_permission(auth.uid(), 'logistics'::module_key, 'edit'::action_key)
          OR public.has_permission(auth.uid(), 'raw-materials'::module_key, 'edit'::action_key)) THEN
    RAISE EXCEPTION 'Insufficient permissions';
  END IF;
  SELECT * INTO v FROM raw_material_movements WHERE id = p_id FOR UPDATE;
  IF NOT FOUND OR v.movement_type <> 'received' OR COALESCE(v.reason, '') !~ '^Bought \(Maintenance\)' THEN
    RAISE EXCEPTION 'Receipt not found';
  END IF;
  SELECT * INTO v_m FROM raw_materials WHERE id = v.material_id FOR UPDATE;
  IF v_m.current_stock < v.quantity THEN
    RAISE EXCEPTION 'Only % left in the Store -- the rest is already used', trim_scale(v_m.current_stock);
  END IF;
  UPDATE raw_materials
     SET current_stock = current_stock - v.quantity,
         current_value = GREATEST(current_value - v.quantity * COALESCE(v.unit_cost, 0), 0),
         updated_at = now()
   WHERE id = v.material_id;
  DELETE FROM raw_material_movements WHERE id = p_id;
  INSERT INTO audit_logs(user_id, factory_id, action, entity, entity_id, old_value)
  VALUES (auth.uid(), v.factory_id, 'maintenance_remove_receipt', 'raw_material_movements', p_id::text, to_jsonb(v));
  RETURN jsonb_build_object('removed', true, 'store_after', v_m.current_stock - v.quantity);
END;
$$;
REVOKE ALL ON FUNCTION public.maintenance_remove_receipt(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.maintenance_remove_receipt(uuid) TO authenticated;

-- ---------------------------------------------------------------- other entries
-- Approved purchase, repair & service, electricity bill.
-- payload: { id?, factory_id, kind: 'purchase'|'repair'|'electricity', expense_date, description, amount,
--   vehicle_id?, asset_name?, approved_by?, paid_by?, payment_method?, details? }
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
  v_cat := CASE v_kind WHEN 'purchase' THEN 'APPROVED PURCHASES' WHEN 'repair' THEN 'REPAIRS & SERVICES' ELSE 'NEPA' END;

  IF v_id IS NULL THEN
    IF NOT public.has_permission(v_uid, 'logistics'::module_key, 'create'::action_key) THEN
      RAISE EXCEPTION 'Insufficient permissions';
    END IF;
    v_number := public.next_maintenance_expense_number(v_factory);
    INSERT INTO maintenance_expenses(factory_id, expense_number, expense_date, category, description, amount,
                                     payment_method, vehicle_id, asset_name, line_kind, approved_by_text, paid_by_text,
                                     details, recorded_by, recorded_by_name)
    VALUES (v_factory, v_number, v_date, v_cat, COALESCE(v_desc, 'Electricity bill'), v_amount,
            NULLIF(btrim(COALESCE(payload->>'payment_method', '')), ''),
            v_vehicle, CASE WHEN v_vehicle IS NULL THEN NULLIF(upper(btrim(COALESCE(payload->>'asset_name', ''))), '') END,
            v_kind, NULLIF(btrim(COALESCE(payload->>'approved_by', '')), ''),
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
           line_kind = v_kind,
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

-- ---------------------------------------------------------------- reading
-- Maintenance's Store items, their balance now and their lines in a period,
-- with each item's balance at the start of it.
CREATE OR REPLACE FUNCTION public.maintenance_stock_sheet(p_factory uuid, p_from date, p_to date)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public AS $$
DECLARE
  v_from timestamptz := (p_from::timestamp) AT TIME ZONE 'Africa/Lagos';
  v_to timestamptz := ((p_to + 1)::timestamp) AT TIME ZONE 'Africa/Lagos';
BEGIN
  IF NOT public._maintenance_reader(auth.uid()) THEN RAISE EXCEPTION 'Insufficient permissions'; END IF;
  RETURN jsonb_build_object(
    'items', COALESCE((
      SELECT jsonb_agg(jsonb_build_object(
               'id', m.id, 'name', m.name, 'unit', m.unit, 'kind', m.maintenance_kind,
               'stock', m.current_stock, 'unit_cost', m.unit_cost,
               -- now, less everything since the start of the period
               'opening', m.current_stock - COALESCE((
                  SELECT SUM(CASE WHEN mv.quantity_after IS NOT NULL AND mv.quantity_before IS NOT NULL
                                  THEN mv.quantity_after - mv.quantity_before
                                  WHEN mv.movement_type::text IN ('received','opening_balance','return_from_production','return_from_rep','returned','produced')
                                  THEN mv.quantity ELSE -mv.quantity END)
                    FROM raw_material_movements mv WHERE mv.material_id = m.id AND mv.created_at >= v_from), 0),
               'closing', m.current_stock - COALESCE((
                  SELECT SUM(CASE WHEN mv.quantity_after IS NOT NULL AND mv.quantity_before IS NOT NULL
                                  THEN mv.quantity_after - mv.quantity_before
                                  WHEN mv.movement_type::text IN ('received','opening_balance','return_from_production','return_from_rep','returned','produced')
                                  THEN mv.quantity ELSE -mv.quantity END)
                    FROM raw_material_movements mv WHERE mv.material_id = m.id AND mv.created_at >= v_to), 0))
             ORDER BY m.maintenance_kind, m.name)
        FROM raw_materials m
       WHERE m.factory_id = p_factory AND m.maintenance_kind IS NOT NULL AND COALESCE(m.active, true)), '[]'::jsonb),
    'moves', COALESCE((
      SELECT jsonb_agg(jsonb_build_object(
               'id', mv.id, 'material_id', mv.material_id, 'type', mv.movement_type, 'quantity', mv.quantity,
               'unit_cost', mv.unit_cost, 'reference', mv.reference, 'reason', mv.reason,
               'at', mv.created_at, 'before', mv.quantity_before, 'after', mv.quantity_after,
               'by', (SELECT COALESCE(NULLIF(full_name, ''), email) FROM profiles WHERE id = mv.user_id))
             ORDER BY mv.created_at)
        FROM raw_material_movements mv JOIN raw_materials m ON m.id = mv.material_id
       WHERE m.factory_id = p_factory AND m.maintenance_kind IS NOT NULL
         AND mv.created_at >= v_from AND mv.created_at < v_to), '[]'::jsonb));
END;
$$;
REVOKE ALL ON FUNCTION public.maintenance_stock_sheet(uuid, date, date) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.maintenance_stock_sheet(uuid, date, date) TO authenticated;

-- ---------------------------------------------------------------- Lugbe b/f
INSERT INTO public.units_of_measure (name, code) VALUES ('Litre', 'LITRE') ON CONFLICT DO NOTHING;

CREATE TEMP TABLE IF NOT EXISTS _mnt_report(n serial, what text, detail text) ON COMMIT PRESERVE ROWS;
TRUNCATE _mnt_report;

DO $$
DECLARE
  v_f uuid := (SELECT id FROM factories WHERE code = 'lugbe');
  v_at constant timestamptz := '2026-12-06 07:00:00+01';
  v_ref constant text := 'LUG-MAINT-BF-2026-12-06';
  l record;
  v_mat uuid;
  v_n int;
  v_cur numeric;
BEGIN
  IF v_f IS NULL THEN INSERT INTO _mnt_report(what, detail) VALUES ('Skipped', 'no Lugbe factory'); RETURN; END IF;
  FOR l IN SELECT * FROM (VALUES
      (1, 'DIESEL (BIG TANK - 600KVA)',  'Litre', 'fuel',    2250::numeric),
      (2, 'DIESEL (SMALL TANK - 55KVA)', 'Litre', 'fuel',    755),
      (3, 'PETROL',                      'Litre', 'fuel',    0),
      (4, 'ENGINE OIL CLASSIC',          'Litre', 'oil',     152),
      (5, 'ENGINE OIL RUBIA',            'Litre', 'oil',     130),
      (6, 'ROTWELL FILLING',             'Piece', 'solvent', 1),
      (7, 'ROTWELL CLEAN',               'Piece', 'solvent', 3),
      (8, 'ROTWELL INK',                 'Piece', 'solvent', 0),
      (9, 'BIZACODE TOP UP',             'Piece', 'solvent', 1),
      (10, 'BIZACODE INK',               'Piece', 'solvent', 1)
    ) AS t(ord, name, unit, kind, bf) ORDER BY ord LOOP
    SELECT count(*) INTO v_n FROM raw_materials r
     WHERE r.factory_id = v_f
       AND lower(regexp_replace(r.name, '[^a-zA-Z0-9]', '', 'g')) = lower(regexp_replace(l.name, '[^a-zA-Z0-9]', '', 'g'));
    IF v_n > 1 THEN
      INSERT INTO _mnt_report(what, detail) VALUES (l.name, 'NOT changed: Lugbe has ' || v_n || ' items with this name');
      CONTINUE;
    END IF;
    SELECT id INTO v_mat FROM raw_materials r
     WHERE r.factory_id = v_f
       AND lower(regexp_replace(r.name, '[^a-zA-Z0-9]', '', 'g')) = lower(regexp_replace(l.name, '[^a-zA-Z0-9]', '', 'g'));
    IF v_mat IS NULL THEN
      v_mat := gen_random_uuid();
      INSERT INTO raw_materials (id, factory_id, name, unit, opening_stock, current_stock, unit_cost, current_value,
                                 reorder_level, minimum_stock, approval_status, active, maintenance_kind)
      VALUES (v_mat, v_f, l.name, l.unit, 0, 0, 0, 0, 0, 0, 'approved', true, l.kind);
    ELSE
      UPDATE raw_materials SET maintenance_kind = l.kind WHERE id = v_mat;
    END IF;

    IF EXISTS (SELECT 1 FROM raw_material_movements WHERE material_id = v_mat AND reference = v_ref) THEN
      INSERT INTO _mnt_report(what, detail)
      VALUES (l.name, 'b/f already posted -- now ' || trim_scale((SELECT current_stock FROM raw_materials WHERE id = v_mat)) || ' ' || l.unit);
      CONTINUE;
    END IF;
    SELECT current_stock INTO v_cur FROM raw_materials WHERE id = v_mat FOR UPDATE;
    IF COALESCE(v_cur, 0) <> 0 OR EXISTS (SELECT 1 FROM raw_material_movements WHERE material_id = v_mat) THEN
      INSERT INTO _mnt_report(what, detail)
      VALUES (l.name, 'NOT changed: already in the Store with ' || trim_scale(COALESCE(v_cur, 0)) || ' ' || l.unit
                      || ' (marked as a Maintenance item)');
      CONTINUE;
    END IF;
    IF l.bf > 0 THEN
      UPDATE raw_materials SET opening_stock = l.bf, current_stock = l.bf,
             current_value = l.bf * COALESCE(unit_cost, 0), updated_at = now()
       WHERE id = v_mat;
      INSERT INTO raw_material_movements (factory_id, material_id, movement_type, quantity, unit_cost, reference,
                                          reason, user_id, quantity_before, quantity_after, created_at)
      VALUES (v_f, v_mat, 'opening_balance', l.bf, 0, v_ref,
              'Balance brought forward from the maintenance sheet (6 Dec 2026)', auth.uid(), 0, l.bf, v_at);
    END IF;
    INSERT INTO _mnt_report(what, detail) VALUES (l.name, 'b/f ' || trim_scale(l.bf) || ' ' || l.unit);
  END LOOP;

  INSERT INTO audit_logs (user_id, factory_id, action, entity, entity_id, new_value)
  VALUES (auth.uid(), v_f, 'maintenance_stock_bf', 'raw_materials', v_ref,
          jsonb_build_object('date', '2026-12-06', 'source', 'Maintenance sheet October 2024, closing figures',
                             'lines', (SELECT jsonb_agg(jsonb_build_object('item', what, 'result', detail)) FROM _mnt_report)));
END $$;

NOTIFY pgrst, 'reload schema';

SELECT n AS "#", what AS "Lugbe Store item", detail AS "Result" FROM _mnt_report ORDER BY n;
