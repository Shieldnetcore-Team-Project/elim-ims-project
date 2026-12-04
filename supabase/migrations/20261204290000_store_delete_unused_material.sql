-- ============================================================================
-- Store: delete a material no longer used (0 in stock); Lugbe's NEW BLOWN
-- JUGS record deleted
-- ----------------------------------------------------------------------------
-- User (2026-12-04): "delete this record from the system and also add delete
-- icon to enable store delete materials that are no longer in use in the
-- factory with zero quantity" -- the record: Lugbe Store, NEW BLOWN JUGS,
-- 1,006 Bottle, N0.00, created 01-12-2026 12:53:07.
--
-- delete_raw_material(p_id): the Store (raw-materials write) of that factory
-- deletes a material whose stock is 0. Refused while anything still holds or
-- waits on it: QC still has some of it, a QC receipt or a Store -> Store issue
-- is waiting, or other records (goods receipts, purchase orders, production
-- requests, costing ...) point at it. Its own stock lines go with it.
-- Audit-logged with the material as it was.
--
-- Then Lugbe's NEW BLOWN JUGS is deleted as asked (stock and all), with its
-- lines. Shows a result table. Safe to run again.
-- ============================================================================

CREATE OR REPLACE FUNCTION public.delete_raw_material(p_id uuid)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE
  v_uid uuid := auth.uid();
  v_m raw_materials%ROWTYPE;
  v_qc numeric;
BEGIN
  IF NOT public.has_permission(v_uid, 'raw-materials'::module_key, 'write'::action_key) THEN
    RAISE EXCEPTION 'Only the Store deletes materials';
  END IF;
  SELECT * INTO v_m FROM raw_materials WHERE id = p_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Material not found'; END IF;
  IF NOT public._works_in_factory(v_uid, v_m.factory_id) THEN RAISE EXCEPTION 'Insufficient permissions'; END IF;
  IF COALESCE(v_m.current_stock, 0) <> 0 THEN
    RAISE EXCEPTION '% still has % % in stock -- only a material at 0 can be deleted',
      v_m.name, trim_scale(v_m.current_stock), COALESCE(v_m.unit, '');
  END IF;
  IF EXISTS (SELECT 1 FROM qc_store_receipts WHERE material_id = p_id AND status = 'pending') THEN
    RAISE EXCEPTION '% has an issue waiting for Quality Control to confirm -- it is still in use', v_m.name;
  END IF;
  v_qc := COALESCE((SELECT SUM(quantity) FROM qc_store_receipts WHERE material_id = p_id AND status = 'confirmed'), 0)
        - COALESCE((SELECT SUM(quantity) FROM qc_store_usage WHERE material_id = p_id), 0);
  IF v_qc > 0 THEN
    RAISE EXCEPTION 'Quality Control still holds % % of % -- it is still in use', trim_scale(v_qc), COALESCE(v_m.unit, ''), v_m.name;
  END IF;
  IF EXISTS (SELECT 1 FROM store_transfer_receipts
              WHERE (material_id = p_id OR source_material_id = p_id) AND status = 'pending') THEN
    RAISE EXCEPTION '% has an issue between the factories'' Stores still waiting -- it is still in use', v_m.name;
  END IF;

  BEGIN
    DELETE FROM raw_materials WHERE id = p_id;  -- its stock lines and receipts go with it
  EXCEPTION WHEN foreign_key_violation THEN
    RAISE EXCEPTION '% is still linked to other records (goods receipts, purchase orders, production or costing) -- it can''t be deleted', v_m.name;
  END;

  INSERT INTO audit_logs(user_id, factory_id, action, entity, entity_id, old_value, new_value)
  VALUES (v_uid, v_m.factory_id, 'delete_raw_material', 'raw_materials', p_id::text, to_jsonb(v_m),
          jsonb_build_object('reason', 'Deleted by the Store: no longer in use, 0 in stock'));
  RETURN jsonb_build_object('id', p_id, 'deleted', true, 'name', v_m.name);
END;
$$;
REVOKE ALL ON FUNCTION public.delete_raw_material(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.delete_raw_material(uuid) TO authenticated;

-- ---------------------------------------------------------------- Lugbe NEW BLOWN JUGS
CREATE TEMP TABLE IF NOT EXISTS _undo_report(n serial, what text, detail text) ON COMMIT PRESERVE ROWS;
TRUNCATE _undo_report;

DO $$
DECLARE
  v_l uuid := (SELECT id FROM factories WHERE code = 'lugbe');
  m raw_materials%ROWTYPE;
  v_lines jsonb;
  v_n int := 0;
BEGIN
  FOR m IN SELECT * FROM raw_materials
            WHERE factory_id = v_l AND name ~* '^\s*new\s*blown\s*jugs?\s*$' LOOP
    SELECT COALESCE(jsonb_agg(to_jsonb(x)), '[]'::jsonb) INTO v_lines
      FROM raw_material_movements x WHERE x.material_id = m.id;
    BEGIN
      DELETE FROM raw_materials WHERE id = m.id;  -- its lines go with it
      INSERT INTO audit_logs(user_id, factory_id, action, entity, entity_id, old_value, new_value)
      VALUES (auth.uid(), v_l, 'delete_raw_material', 'raw_materials', m.id::text,
              jsonb_build_object('material', to_jsonb(m), 'lines', v_lines),
              jsonb_build_object('reason', 'Record deleted from Lugbe Store (user, 2026-12-04)'));
      INSERT INTO _undo_report(what, detail)
      VALUES ('DELETED: Lugbe ' || m.name,
              'was ' || trim_scale(m.current_stock) || ' ' || COALESCE(m.unit, '') || ', '
                || jsonb_array_length(v_lines) || ' stock line(s) removed with it');
      v_n := v_n + 1;
    EXCEPTION WHEN foreign_key_violation THEN
      INSERT INTO _undo_report(what, detail)
      VALUES ('NOT deleted: Lugbe ' || m.name, 'still linked to other records: ' || SQLERRM);
    END;
  END LOOP;
  IF v_n = 0 AND NOT EXISTS (SELECT 1 FROM _undo_report) THEN
    INSERT INTO _undo_report(what, detail) VALUES ('Nothing to delete', 'Lugbe has no NEW BLOWN JUGS material (already done)');
  END IF;
END $$;

NOTIFY pgrst, 'reload schema';

SELECT what, detail FROM _undo_report ORDER BY n;
