-- Fuel & Oil: the Store manager (or Maintenance) can add a new oil / fuel /
-- solvent item from the Receive dialog. It is a Store raw material marked with
-- maintenance_kind, so it shows in the Store and on Fuel & Oil, both factories.
CREATE OR REPLACE FUNCTION public.maintenance_add_item(p_factory uuid, p_name text, p_unit text, p_kind text)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE
  v_uid uuid := auth.uid();
  v_name text := upper(btrim(COALESCE(p_name, '')));
  v_id uuid;
BEGIN
  IF NOT (public.has_permission(v_uid, 'logistics'::module_key, 'create'::action_key)
          OR public.has_permission(v_uid, 'raw-materials'::module_key, 'create'::action_key)) THEN
    RAISE EXCEPTION 'Insufficient permissions';
  END IF;
  PERFORM public._assert_my_factory(p_factory);
  IF v_name = '' THEN RAISE EXCEPTION 'Enter the item name'; END IF;
  IF p_kind NOT IN ('fuel', 'oil', 'solvent') THEN RAISE EXCEPTION 'Pick fuel, oil or solvent'; END IF;
  IF COALESCE(btrim(p_unit), '') = '' THEN RAISE EXCEPTION 'Pick the unit'; END IF;
  SELECT id INTO v_id FROM raw_materials
   WHERE factory_id = p_factory
     AND lower(regexp_replace(name, '[^a-zA-Z0-9]', '', 'g')) = lower(regexp_replace(v_name, '[^a-zA-Z0-9]', '', 'g'))
   LIMIT 1;
  IF v_id IS NOT NULL THEN
    UPDATE raw_materials SET maintenance_kind = p_kind, active = true WHERE id = v_id;
    RETURN v_id;
  END IF;
  v_id := gen_random_uuid();
  INSERT INTO raw_materials (id, factory_id, name, unit, opening_stock, current_stock, unit_cost, current_value,
                             reorder_level, minimum_stock, approval_status, active, maintenance_kind)
  VALUES (v_id, p_factory, v_name, p_unit, 0, 0, 0, 0, 0, 0, 'approved', true, p_kind);
  RETURN v_id;
END;
$$;
REVOKE ALL ON FUNCTION public.maintenance_add_item(uuid, text, text, text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.maintenance_add_item(uuid, text, text, text) TO authenticated;
NOTIFY pgrst, 'reload schema';
