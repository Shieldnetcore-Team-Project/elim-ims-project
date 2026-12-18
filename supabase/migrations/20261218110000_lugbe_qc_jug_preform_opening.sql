-- ============================================================================
-- Lugbe: opening stock of jug preforms held by Quality Control
-- ----------------------------------------------------------------------------
-- User (2026-12-18): QC could not record 3,500 blown jugs because the system
-- only knew of the 546 preforms the Store had issued; the preforms QC already
-- had were never entered.
--
-- qc_set_jug_preform_opening sets that figure for one QC person and one jug
-- preform. Entering it again replaces the earlier figure (only the difference
-- is posted). It is dated the last day of the previous month, so it reads as
-- "Opening" on this month's preform report. The Store's stock is not touched.
-- Lugbe only (Kubwa unchanged). Audit-logged. Safe to run again.
-- ============================================================================

ALTER TABLE public.preform_movements DROP CONSTRAINT IF EXISTS preform_movements_movement_type_check;
ALTER TABLE public.preform_movements ADD CONSTRAINT preform_movements_movement_type_check
  CHECK (movement_type IN ('issue_in', 'issue_reversed', 'good_bottles', 'damaged_preforms', 'damaged_bottles',
                           'other_losses', 'usage_reversed', 'opening_stock'));

CREATE OR REPLACE FUNCTION public.qc_set_jug_preform_opening(payload jsonb)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE
  v_uid uuid := auth.uid();
  v_factory uuid := NULLIF(payload->>'factory_id', '')::uuid;
  v_material uuid := NULLIF(payload->>'material_id', '')::uuid;
  v_operator uuid := COALESCE(NULLIF(payload->>'operator_id', '')::uuid, auth.uid());
  v_qty numeric := NULLIF(payload->>'quantity', '')::numeric;
  v_date date := date_trunc('month', now() AT TIME ZONE 'Africa/Lagos')::date - 1;
  v_old numeric;
  v_held numeric;
BEGIN
  IF NOT public.has_permission(v_uid, 'goods-receiving'::module_key, 'submit'::action_key) THEN
    RAISE EXCEPTION 'Only Quality Control enters its preform opening stock';
  END IF;
  IF v_operator <> v_uid AND NOT (public._pf_can('reverse') OR public._pf_is_admin()) THEN
    RAISE EXCEPTION 'You can only enter your own opening stock';
  END IF;
  IF v_factory IS NULL OR NOT public._works_in_factory(v_uid, v_factory)
     OR NOT public._works_in_factory(v_operator, v_factory) THEN
    RAISE EXCEPTION 'Insufficient permissions';
  END IF;
  IF NOT EXISTS (SELECT 1 FROM factories WHERE id = v_factory AND code = 'lugbe') THEN
    RAISE EXCEPTION 'Jug preform opening stock is for Lugbe only';
  END IF;
  IF NOT EXISTS (SELECT 1 FROM raw_materials WHERE id = v_material AND factory_id = v_factory AND name ~* 'jug') THEN
    RAISE EXCEPTION 'Pick the jug preform';
  END IF;
  IF v_qty IS NULL OR v_qty < 0 OR v_qty <> trunc(v_qty) THEN
    RAISE EXCEPTION 'Enter a whole number of preforms';
  END IF;

  -- Locked, so two saves cannot both post the difference.
  INSERT INTO preform_holdings(factory_id, operator_id, material_id, quantity)
  VALUES (v_factory, v_operator, v_material, 0)
  ON CONFLICT (operator_id, material_id) DO NOTHING;
  PERFORM 1 FROM preform_holdings WHERE operator_id = v_operator AND material_id = v_material FOR UPDATE;

  SELECT COALESCE(SUM(quantity), 0) INTO v_old FROM preform_movements
   WHERE operator_id = v_operator AND material_id = v_material AND movement_type = 'opening_stock';
  v_held := public._pf_move(v_factory, v_operator, v_material, 'opening_stock', v_qty - v_old, v_date,
                            NULL, NULL, NULL, 'Opening stock');
  IF v_held IS NOT NULL THEN
    PERFORM public._pf_audit(v_factory, 'qc_set_jug_preform_opening', 'preform_holdings', v_material,
      jsonb_build_object('operator_id', v_operator, 'opening', v_old),
      jsonb_build_object('operator_id', v_operator, 'opening', v_qty, 'held', v_held));
  END IF;
  RETURN jsonb_build_object('opening', v_qty, 'held', v_held);
END;
$$;
REVOKE ALL ON FUNCTION public.qc_set_jug_preform_opening(jsonb) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.qc_set_jug_preform_opening(jsonb) TO authenticated;

NOTIFY pgrst, 'reload schema';
