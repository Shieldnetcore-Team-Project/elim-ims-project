-- ============================================================================
-- Acceptance tests: Lugbe Maintenance fuel sheet (20261206110000)
-- Store uses come off the Store at once, corrections and deletes give it
-- back, receipts come in, other entries save, the sheet reads it all.
-- ============================================================================

INSERT INTO factories(id, code, name) VALUES ('fa000000-0000-0000-0000-0000000000a1', 'mfuel', 'Fuel Test Factory');
INSERT INTO auth.users(id, email) VALUES ('a0000000-0000-0000-0000-0000000000a1', 'admin@mfuel');
INSERT INTO user_roles(user_id, role, factory_id) VALUES
  ('a0000000-0000-0000-0000-0000000000a1', 'super_admin', NULL) ON CONFLICT DO NOTHING;
INSERT INTO vehicles(id, factory_id, plate_number) VALUES
  ('ee000000-0000-0000-0000-0000000000a1', 'fa000000-0000-0000-0000-0000000000a1', 'RSH 704 XG');
INSERT INTO raw_materials(id, factory_id, name, unit, opening_stock, current_stock, unit_cost, current_value,
                          reorder_level, minimum_stock, approval_status, active, maintenance_kind) VALUES
  ('d0000000-0000-0000-0000-0000000000a1', 'fa000000-0000-0000-0000-0000000000a1', 'DIESEL', 'Litre', 2250, 2250, 1000, 2250000, 0, 0, 'approved', true, 'fuel'),
  ('d0000000-0000-0000-0000-0000000000a2', 'fa000000-0000-0000-0000-0000000000a1', 'ROTWELL INK', 'Piece', 1, 1, 0, 0, 0, 0, 'approved', true, 'solvent');

CREATE OR REPLACE FUNCTION pg_temp.check(p_ok boolean, p_msg text) RETURNS void LANGUAGE plpgsql AS $$
BEGIN IF p_ok IS NOT TRUE THEN RAISE EXCEPTION 'ASSERTION FAILED: %', p_msg; END IF; END;
$$;

-- @@ Test 1: use, correct, delete, refuse over stock
DO $$
DECLARE r jsonb; v_id uuid; s numeric; ok boolean := false;
BEGIN
  PERFORM set_config('test.uid', 'a0000000-0000-0000-0000-0000000000a1', false);
  r := public.save_maintenance_stock_use(jsonb_build_object(
    'factory_id','fa000000-0000-0000-0000-0000000000a1','material_id','d0000000-0000-0000-0000-0000000000a1',
    'asset_name','600kva gen','driver_name','Paul/Mike','quantity',150,'unit_price',1158,'expense_date','2026-12-05'));
  v_id := (r->>'id')::uuid;
  s := (SELECT current_stock FROM raw_materials WHERE id = 'd0000000-0000-0000-0000-0000000000a1');
  PERFORM pg_temp.check(s = 2100, 'store down by 150');
  PERFORM pg_temp.check((SELECT amount = 173700 AND asset_name = '600KVA GEN' AND category = 'FUEL' AND movement_id IS NOT NULL
                           FROM maintenance_expenses WHERE id = v_id), 'expense row: amount, asset, head, ledger line');
  PERFORM pg_temp.check((SELECT count(*) = 1 FROM raw_material_movements
                          WHERE material_id = 'd0000000-0000-0000-0000-0000000000a1' AND movement_type = 'issued'
                            AND quantity_before = 2250 AND quantity_after = 2100), 'one Store line');

  PERFORM public.save_maintenance_stock_use(jsonb_build_object('id', v_id,
    'factory_id','fa000000-0000-0000-0000-0000000000a1','material_id','d0000000-0000-0000-0000-0000000000a1',
    'vehicle_id','ee000000-0000-0000-0000-0000000000a1','quantity',200,'amount',231600));
  s := (SELECT current_stock FROM raw_materials WHERE id = 'd0000000-0000-0000-0000-0000000000a1');
  PERFORM pg_temp.check(s = 2050, 'correction: back 150, off 200');
  PERFORM pg_temp.check((SELECT count(*) = 1 FROM raw_material_movements
                          WHERE material_id = 'd0000000-0000-0000-0000-0000000000a1' AND movement_type = 'issued'), 'still one line');

  PERFORM public.delete_maintenance_expense(v_id);
  s := (SELECT current_stock FROM raw_materials WHERE id = 'd0000000-0000-0000-0000-0000000000a1');
  PERFORM pg_temp.check(s = 2250, 'delete gives it back');
  PERFORM pg_temp.check(NOT EXISTS (SELECT 1 FROM raw_material_movements
                          WHERE material_id = 'd0000000-0000-0000-0000-0000000000a1' AND movement_type = 'issued'), 'line gone');

  BEGIN
    PERFORM public.save_maintenance_stock_use(jsonb_build_object(
      'factory_id','fa000000-0000-0000-0000-0000000000a1','material_id','d0000000-0000-0000-0000-0000000000a1',
      'asset_name','600KVA GEN','quantity',3000,'unit_price',1000));
  EXCEPTION WHEN OTHERS THEN ok := SQLERRM LIKE 'Only 2250%';
  END;
  PERFORM pg_temp.check(ok, 'more than the Store holds is refused');

  -- solvent with no price
  r := public.save_maintenance_stock_use(jsonb_build_object(
    'factory_id','fa000000-0000-0000-0000-0000000000a1','material_id','d0000000-0000-0000-0000-0000000000a2',
    'asset_name','Rotwell coder','quantity',1));
  PERFORM pg_temp.check((SELECT amount = 0 AND line_kind = 'solvent' FROM maintenance_expenses WHERE id = (r->>'id')::uuid), 'solvent at 0');
END $$;

-- @@ Test 2: receipt in and out; entries; sheet
DO $$
DECLARE r jsonb; s numeric; sheet jsonb;
BEGIN
  PERFORM set_config('test.uid', 'a0000000-0000-0000-0000-0000000000a1', false);
  r := public.maintenance_receive_stock(jsonb_build_object(
    'factory_id','fa000000-0000-0000-0000-0000000000a1','material_id','d0000000-0000-0000-0000-0000000000a1',
    'quantity',5000,'unit_price',1170,'receipt_no','153','supplier','Surpass'));
  s := (SELECT current_stock FROM raw_materials WHERE id = 'd0000000-0000-0000-0000-0000000000a1');
  PERFORM pg_temp.check(s = 7250, 'receipt adds');
  PERFORM public.maintenance_remove_receipt((r->>'id')::uuid);
  s := (SELECT current_stock FROM raw_materials WHERE id = 'd0000000-0000-0000-0000-0000000000a1');
  PERFORM pg_temp.check(s = 2250, 'receipt removed');

  r := public.save_maintenance_entry(jsonb_build_object('factory_id','fa000000-0000-0000-0000-0000000000a1',
    'kind','repair','description','Alignment on Cheers bus','amount',4000,'vehicle_id','ee000000-0000-0000-0000-0000000000a1',
    'approved_by','MD/CEO','paid_by','ACCT'));
  PERFORM pg_temp.check((SELECT category = 'REPAIRS & SERVICES' AND approved_by_text = 'MD/CEO' FROM maintenance_expenses WHERE id = (r->>'id')::uuid), 'repair saved');
  r := public.save_maintenance_entry(jsonb_build_object('factory_id','fa000000-0000-0000-0000-0000000000a1',
    'kind','electricity','amount',250000,'details',jsonb_build_object('consumption',1200,'rate',209)));
  PERFORM pg_temp.check((SELECT category = 'NEPA' AND (details->>'rate')::numeric = 209 FROM maintenance_expenses WHERE id = (r->>'id')::uuid), 'electricity saved');

  sheet := public.maintenance_stock_sheet('fa000000-0000-0000-0000-0000000000a1', current_date - 1, current_date);
  PERFORM pg_temp.check(jsonb_array_length(sheet->'items') = 2, 'two items');
  PERFORM pg_temp.check((SELECT (i->>'closing')::numeric = 2250 FROM jsonb_array_elements(sheet->'items') i WHERE i->>'name' = 'DIESEL'), 'closing');
END $$;
