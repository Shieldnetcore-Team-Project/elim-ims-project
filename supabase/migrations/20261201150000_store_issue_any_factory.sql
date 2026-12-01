-- ============================================================================
-- Store issues: every factory's Store issues to every other factory's PM / QC
-- ----------------------------------------------------------------------------
-- User (2026-12-01): "store should be able to see all factories to select when
-- issuing stocks out also with the names of all PM's and QC's of the entire
-- elim factory to enable them issuing stocks to them"; "all factories should
-- be able to issue materials to each of them". Answers to the follow-up
-- questions: an issue to another factory lands in that factory's own flow;
-- Jos stays a site issue.
--
-- Until now only Kubwa's Store could send to another factory (Lugbe QC or
-- Lugbe PM, `lugbe_to`, 20261121160000). Now:
--   * issue_raw_material() takes `to_factory` ('water' = Kubwa | 'lugbe') and
--     `to_dept` ('quality_control' | 'production'), optionally with
--     issued_to_user = a named PM / QC person of that factory. The sending
--     Store files it under the receiving factory (issued_to_department
--     'kubwa' or 'lugbe'; 'kubwa' is new); the receiving factory's material of
--     the same name (created at zero if missing) records it arriving
--     ("transferred", "Received from <factory> Store") and at once issues it
--     to its QC (a Received from Store line for that person / QC to confirm)
--     or its Production Manager (Process Material Qty In) -- exactly as
--     Kubwa -> Lugbe already worked. `lugbe_to` still works (= to_factory
--     'lugbe').
--   * Jos stays a site issue (no stock added at Jos). It may now name a Jos
--     production person (issued_to_user, a Jos-home account) besides who
--     collected it.
--   * issue_recipients_all(): every active PM and QC of Kubwa and Lugbe, and
--     Jos production people, with their factory, for the Store's Issue list.
--     issue_recipients() (own factory) is unchanged.
-- Own-factory issues work exactly as before. Safe to run again.
-- ============================================================================

-- 1. 'kubwa' as an issue destination ------------------------------------------
DO $$
DECLARE c text;
BEGIN
  FOR c IN SELECT conname FROM pg_constraint
            WHERE conrelid = 'public.raw_material_movements'::regclass AND contype = 'c'
              AND pg_get_constraintdef(oid) ILIKE '%issued_to_department%'
  LOOP
    EXECUTE format('ALTER TABLE public.raw_material_movements DROP CONSTRAINT %I', c);
  END LOOP;
END $$;
ALTER TABLE public.raw_material_movements
  ADD CONSTRAINT raw_material_movements_issued_to_department_check
  CHECK (issued_to_department IS NULL
         OR issued_to_department IN ('production', 'quality_control', 'lugbe', 'jos', 'kubwa'));

-- 2. Who the Store can issue to, in every factory -----------------------------
CREATE OR REPLACE FUNCTION public.issue_recipients_all()
RETURNS TABLE (id uuid, full_name text, department text, factory_code text, factory_name text)
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public AS $$
#variable_conflict use_column
DECLARE
  v_kubwa uuid := (SELECT f.id FROM factories f WHERE f.code = 'water');
  v_jos uuid := (SELECT f.id FROM factories f WHERE f.code = 'jos');
BEGIN
  IF NOT (public.has_permission(auth.uid(), 'raw-materials'::module_key, 'view'::action_key)
       OR public.has_permission(auth.uid(), 'raw-materials'::module_key, 'write'::action_key)) THEN
    RAISE EXCEPTION 'Insufficient permissions';
  END IF;
  RETURN QUERY
  SELECT p.id, COALESCE(NULLIF(p.full_name, ''), p.email)::text, d.dept, f.code, f.name
    FROM profiles p
    CROSS JOIN (VALUES ('production'), ('quality_control')) AS d(dept)
    JOIN factories f ON f.id = COALESCE(p.active_factory_id, v_kubwa)
   WHERE COALESCE(p.status, 'active') = 'active'
     AND f.code IN ('water', 'lugbe')
     AND public._issue_department_member(p.id, d.dept)
  UNION ALL
  -- Jos: its own module; people whose home factory is Jos and who work Jos
  -- Production (jos_dept_access, when Jos is set up).
  SELECT p.id, COALESCE(NULLIF(p.full_name, ''), p.email)::text, 'production', 'jos', f.name
    FROM profiles p JOIN factories f ON f.id = p.active_factory_id
   WHERE v_jos IS NOT NULL AND p.active_factory_id = v_jos
     AND COALESCE(p.status, 'active') = 'active'
     AND to_regclass('public.jos_dept_access') IS NOT NULL
     AND public._jos_works_production(p.id)
   ORDER BY 4, 3, 2;
END;
$$;

-- Jos Production people (jos_dept_access may not exist yet: read dynamically).
CREATE OR REPLACE FUNCTION public._jos_works_production(p_user uuid)
RETURNS boolean LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public AS $$
DECLARE v boolean := false;
BEGIN
  IF to_regclass('public.jos_dept_access') IS NULL THEN RETURN false; END IF;
  EXECUTE 'SELECT EXISTS (SELECT 1 FROM jos_dept_access WHERE user_id = $1 AND department = ''production'')'
    INTO v USING p_user;
  RETURN v;
END;
$$;
REVOKE ALL ON FUNCTION public._jos_works_production(uuid) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.issue_recipients_all() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.issue_recipients_all() TO authenticated;

-- 3. Issue, to any factory -----------------------------------------------------
-- As 20261121160000, generalised from "Kubwa -> Lugbe" to "this factory ->
-- the other factory", plus a named person there and a named Jos person.
CREATE OR REPLACE FUNCTION public.issue_raw_material(payload jsonb)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_uid uuid := auth.uid();
  v_material_id uuid := (payload->>'material_id')::uuid;
  v_qty numeric := (payload->>'quantity')::numeric;
  v_reason text := NULLIF(btrim(COALESCE(payload->>'reason', '')), '');
  v_note text;
  v_reference text := payload->>'reference';
  v_purpose text := COALESCE(payload->>'purpose', 'production');
  v_dept text := NULLIF(payload->>'issued_to_department', '');
  v_to_user uuid := NULLIF(payload->>'issued_to_user', '')::uuid;
  v_collected_by text := NULLIF(btrim(COALESCE(payload->>'collected_by', '')), '');
  v_to_code text := NULLIF(payload->>'to_factory', '');
  v_to_dept text := NULLIF(payload->>'to_dept', '');
  v_site boolean;
  v_to_label text;
  v_movement_type movement_type;
  v_material raw_materials%ROWTYPE;
  v_move_cost numeric;
  v_dest uuid;
  v_dest_name text;
  v_src_name text;
  v_dst raw_materials%ROWTYPE;
BEGIN
  IF NOT public.has_permission(v_uid, 'raw-materials'::module_key, 'write'::action_key) THEN RAISE EXCEPTION 'Insufficient permissions'; END IF;
  IF v_qty IS NULL OR v_qty <= 0 THEN RAISE EXCEPTION 'Quantity must be > 0'; END IF;

  -- Older form: lugbe_to = to Lugbe's QC / PM.
  IF NULLIF(payload->>'lugbe_to', '') IS NOT NULL AND v_to_code IS NULL THEN
    v_to_code := 'lugbe';
    v_to_dept := payload->>'lugbe_to';
  END IF;
  IF v_to_code IS NOT NULL THEN
    IF v_to_code NOT IN ('water', 'lugbe') THEN RAISE EXCEPTION 'Issue to Kubwa or Lugbe Factory'; END IF;
    IF v_to_dept IS NULL OR v_to_dept NOT IN ('quality_control', 'production') THEN
      RAISE EXCEPTION 'Pick that factory''s Quality Control or Production Manager';
    END IF;
    v_dept := CASE v_to_code WHEN 'water' THEN 'kubwa' ELSE 'lugbe' END;
  END IF;

  IF v_dept IS NOT NULL AND v_dept NOT IN ('production', 'quality_control', 'lugbe', 'jos', 'kubwa') THEN
    RAISE EXCEPTION 'Issue to Production, Quality Control, Kubwa, Lugbe or Jos';
  END IF;
  IF v_dept = 'kubwa' AND v_to_code IS NULL THEN
    RAISE EXCEPTION 'Pick Kubwa''s Quality Control or Production Manager';
  END IF;
  v_site := v_dept IN ('lugbe', 'jos', 'kubwa');

  IF v_to_user IS NOT NULL THEN
    IF v_dept IS NULL THEN RAISE EXCEPTION 'Pick the department the person belongs to'; END IF;
    IF v_to_code IS NOT NULL THEN
      -- A named PM / QC of the receiving factory.
      IF NOT public._issue_department_member(v_to_user, v_to_dept)
         OR COALESCE((SELECT active_factory_id FROM profiles WHERE id = v_to_user),
                     (SELECT id FROM factories WHERE code = 'water'))
            IS DISTINCT FROM (SELECT id FROM factories WHERE code = v_to_code) THEN
        RAISE EXCEPTION 'That person is not % of %',
          CASE v_to_dept WHEN 'production' THEN 'a Production Manager' ELSE 'in Quality Control' END,
          (SELECT name FROM factories WHERE code = v_to_code);
      END IF;
    ELSIF v_dept = 'jos' THEN
      IF (SELECT active_factory_id FROM profiles WHERE id = v_to_user)
         IS DISTINCT FROM (SELECT id FROM factories WHERE code = 'jos') THEN
        RAISE EXCEPTION 'That person is not a Jos Factory account';
      END IF;
    ELSIF v_site THEN
      RAISE EXCEPTION 'An issue to a site names who collected it, not a user';
    ELSIF NOT public._issue_department_member(v_to_user, v_dept) THEN
      RAISE EXCEPTION 'That person is not in %', CASE v_dept WHEN 'production' THEN 'Production' ELSE 'Quality Control' END;
    END IF;
  END IF;
  -- Stock sent to another site is a general issue, not production use here.
  IF v_site THEN v_purpose := 'general'; END IF;
  v_movement_type := CASE WHEN v_purpose = 'production' THEN 'used_for_production'::movement_type ELSE 'issued'::movement_type END;

  SELECT * INTO v_material FROM raw_materials WHERE id = v_material_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Raw material not found'; END IF;
  IF NOT public._works_in_factory(v_uid, v_material.factory_id) THEN RAISE EXCEPTION 'Insufficient permissions'; END IF;
  IF v_material.current_stock < v_qty THEN
    RAISE EXCEPTION 'Insufficient stock: have %, need %', v_material.current_stock, v_qty;
  END IF;
  v_move_cost := public.avg_unit_cost(v_material.current_value, v_material.current_stock, v_material.unit_cost);
  v_src_name := (SELECT replace(name, ' Factory', '') FROM factories WHERE id = v_material.factory_id);

  IF v_to_code IS NOT NULL THEN
    v_dest := (SELECT id FROM factories WHERE code = v_to_code);
    IF v_dest IS NULL THEN RAISE EXCEPTION 'That factory is not set up'; END IF;
    IF v_material.factory_id = v_dest THEN RAISE EXCEPTION 'This material is already in that factory -- issue to its own QC / Production'; END IF;
    v_dest_name := (SELECT replace(name, ' Factory', '') FROM factories WHERE id = v_dest);
  END IF;

  v_note := v_reason;
  IF v_dept IS NOT NULL THEN
    v_to_label := 'Issued to ' || CASE v_dept WHEN 'production' THEN 'Production Manager'
                                              WHEN 'quality_control' THEN 'Quality Control'
                                              WHEN 'lugbe' THEN 'Lugbe'
                                              WHEN 'kubwa' THEN 'Kubwa'
                                              ELSE 'Jos' END
                  || CASE v_to_dept WHEN 'quality_control' THEN ' — Quality Control'
                                    WHEN 'production' THEN ' — Production Manager'
                                    ELSE '' END
                  || COALESCE(' — ' || (SELECT COALESCE(NULLIF(full_name, ''), email) FROM profiles WHERE id = v_to_user), '')
                  || CASE WHEN v_site AND v_collected_by IS NOT NULL THEN ' — collected by ' || v_collected_by ELSE '' END;
    v_reason := CASE WHEN v_reason IS NULL THEN v_to_label ELSE v_to_label || ': ' || v_reason END;
  END IF;

  UPDATE raw_materials SET
    current_stock = current_stock - v_qty,
    current_value = current_value - v_qty * v_move_cost,
    updated_at = now()
  WHERE id = v_material_id;

  INSERT INTO raw_material_movements(factory_id, material_id, movement_type, quantity, unit_cost, reference, reason, user_id,
                                     quantity_before, quantity_after, issued_to_department, issued_to_user)
  VALUES (v_material.factory_id, v_material_id, v_movement_type, v_qty, v_move_cost, v_reference, v_reason, v_uid,
          v_material.current_stock, v_material.current_stock - v_qty, v_dept, v_to_user);

  -- Another factory: arrives in its Store and goes straight on to its QC / PM.
  IF v_dest IS NOT NULL THEN
    SELECT * INTO v_dst FROM raw_materials
     WHERE factory_id = v_dest
       AND lower(btrim(name)) = lower(btrim(v_material.name))
     ORDER BY (unit = v_material.unit) DESC, active DESC, created_at
     LIMIT 1
     FOR UPDATE;
    IF NOT FOUND THEN
      INSERT INTO raw_materials
      SELECT (jsonb_populate_record(NULL::raw_materials, to_jsonb(v_material) || jsonb_build_object(
        'id', gen_random_uuid(), 'factory_id', v_dest,
        'category_id', (SELECT c2.id FROM material_categories c1
                          JOIN material_categories c2
                            ON c2.factory_id = v_dest AND lower(c2.name) = lower(c1.name)
                         WHERE c1.id = v_material.category_id LIMIT 1),
        'brand_id', NULL, 'supplier_id', NULL, 'output_product_id', NULL,
        'current_stock', 0, 'current_value', 0, 'opening_stock', 0,
        'created_by', v_uid, 'created_at', now(), 'updated_at', now()))).*
      RETURNING * INTO v_dst;
    END IF;

    INSERT INTO raw_material_movements(factory_id, material_id, movement_type, quantity, unit_cost, reference, reason, user_id,
                                       quantity_before, quantity_after)
    VALUES (v_dest, v_dst.id, 'transferred', v_qty, v_move_cost, v_reference,
            'Received from ' || v_src_name || ' Store'
              || CASE WHEN v_collected_by IS NOT NULL THEN ' — collected by ' || v_collected_by ELSE '' END,
            v_uid, v_dst.current_stock, v_dst.current_stock + v_qty);

    INSERT INTO raw_material_movements(factory_id, material_id, movement_type, quantity, unit_cost, reference, reason, user_id,
                                       quantity_before, quantity_after, issued_to_department, issued_to_user)
    VALUES (v_dest, v_dst.id,
            CASE v_to_dept WHEN 'production' THEN 'used_for_production'::movement_type ELSE 'issued'::movement_type END,
            v_qty, v_move_cost, v_reference,
            CASE v_to_dept WHEN 'production' THEN 'Issued to Production Manager' ELSE 'Issued to Quality Control' END
              || COALESCE(' — ' || (SELECT COALESCE(NULLIF(full_name, ''), email) FROM profiles WHERE id = v_to_user), '')
              || ' — from ' || v_src_name || ' Store' || COALESCE(': ' || v_note, ''),
            v_uid, v_dst.current_stock + v_qty, v_dst.current_stock, v_to_dept, v_to_user);

    UPDATE raw_materials SET updated_at = now() WHERE id = v_dst.id;
  END IF;

  RETURN jsonb_build_object('material_id', v_material_id, 'destination_material_id', v_dst.id,
                            'lugbe_material_id', CASE WHEN v_to_code = 'lugbe' THEN v_dst.id END);
END;
$$;
REVOKE ALL ON FUNCTION public.issue_raw_material(jsonb) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.issue_raw_material(jsonb) TO authenticated;

NOTIFY pgrst, 'reload schema';
