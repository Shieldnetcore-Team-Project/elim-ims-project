-- Lugbe: Liman Gospel's opening stock of JUG PREFORM = 59 pieces (user, 2026-12-18).
-- Run AFTER 20261218110000_lugbe_qc_jug_preform_opening.sql. Safe to run again:
-- it sets the opening to 59, it does not add 59 each time.
DO $$
DECLARE
  v_factory uuid := (SELECT id FROM factories WHERE code = 'lugbe');
  v_material uuid;
  v_operator uuid;
  v_old numeric;
  v_held numeric;
BEGIN
  SELECT id INTO STRICT v_material FROM raw_materials
   WHERE factory_id = v_factory AND upper(btrim(name)) = 'JUG PREFORM';
  -- The person holding this preform whose name is Liman Gospel.
  SELECT h.operator_id INTO STRICT v_operator FROM preform_holdings h
    JOIN profiles p ON p.id = h.operator_id
   WHERE h.material_id = v_material AND p.full_name ILIKE '%liman%';
  SELECT COALESCE(SUM(quantity), 0) INTO v_old FROM preform_movements
   WHERE operator_id = v_operator AND material_id = v_material AND movement_type = 'opening_stock';
  v_held := public._pf_move(v_factory, v_operator, v_material, 'opening_stock', 59 - v_old,
                            date_trunc('month', now() AT TIME ZONE 'Africa/Lagos')::date - 1,
                            NULL, NULL, NULL, 'Opening stock');
  IF v_held IS NOT NULL THEN
    PERFORM public._pf_audit(v_factory, 'qc_set_jug_preform_opening', 'preform_holdings', v_material,
      jsonb_build_object('operator_id', v_operator, 'opening', v_old),
      jsonb_build_object('operator_id', v_operator, 'opening', 59, 'held', v_held));
  END IF;
END $$;

-- Check: opening should read 59.
SELECT p.full_name, m.name, h.quantity AS held,
       (SELECT SUM(x.quantity) FROM preform_movements x
         WHERE x.operator_id = h.operator_id AND x.material_id = h.material_id
           AND x.movement_type = 'opening_stock') AS opening
  FROM preform_holdings h
  JOIN raw_materials m ON m.id = h.material_id
  JOIN profiles p ON p.id = h.operator_id
 WHERE upper(btrim(m.name)) = 'JUG PREFORM';
