-- Compressor Oil (Litre) as a Fuel & Oil / Store item in both factories.
-- Lugbe opens with 100 L; Kubwa gets the item at 0 (receive it on Fuel & Oil).
DO $$
DECLARE
  f record; v_mat uuid; v_qty numeric;
  v_ref constant text := 'MAINT-COMPRESSOR-OIL-2026-12-23';
BEGIN
  INSERT INTO public.units_of_measure (name, code) VALUES ('Litre', 'LITRE') ON CONFLICT DO NOTHING;
  FOR f IN SELECT id, code FROM factories WHERE code IN ('kubwa', 'lugbe') LOOP
    SELECT id INTO v_mat FROM raw_materials r
     WHERE r.factory_id = f.id
       AND lower(regexp_replace(r.name, '[^a-zA-Z0-9]', '', 'g')) = 'compressoroil' LIMIT 1;
    IF v_mat IS NULL THEN
      v_mat := gen_random_uuid();
      INSERT INTO raw_materials (id, factory_id, name, unit, opening_stock, current_stock, unit_cost, current_value,
                                 reorder_level, minimum_stock, approval_status, active, maintenance_kind)
      VALUES (v_mat, f.id, 'COMPRESSOR OIL', 'Litre', 0, 0, 0, 0, 0, 0, 'approved', true, 'oil');
    ELSE
      UPDATE raw_materials SET maintenance_kind = 'oil' WHERE id = v_mat;
    END IF;
    v_qty := CASE WHEN f.code = 'lugbe' THEN 100 ELSE 0 END;
    IF v_qty > 0 AND NOT EXISTS (SELECT 1 FROM raw_material_movements WHERE material_id = v_mat AND reference = v_ref) THEN
      UPDATE raw_materials SET opening_stock = opening_stock + v_qty, current_stock = current_stock + v_qty,
             updated_at = now() WHERE id = v_mat;
      INSERT INTO raw_material_movements (factory_id, material_id, movement_type, quantity, unit_cost, reference,
                                          reason, user_id, quantity_before, quantity_after)
      VALUES (f.id, v_mat, 'opening_balance', v_qty, 0, v_ref, 'Compressor oil added (100 litres)',
              auth.uid(), 0, v_qty);
    END IF;
  END LOOP;
END $$;
NOTIFY pgrst, 'reload schema';
