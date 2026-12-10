-- ============================================================================
-- A material added in one factory's Store is also set up in the other's
-- ----------------------------------------------------------------------------
-- User (2026-12-10): Stella (Lugbe Store) adds stock -> it adds; issues to
-- departments -> it comes off her store; "when she add new materials, it
-- should also be seen in the other factory so that when she's issuing stock
-- on that material the other store receiving will see it and accept". Then:
-- "same way with kubwa when store add a new material, lugbe should be able
-- to see the new materials ... both factories should see and accept".
--
-- Restock (posted at once, 20261023120000) and issues (stock out at once,
-- 20261204310000) already work that way. New here: when a material is added
-- in Kubwa or Lugbe, the same material (name, unit, category by name, type,
-- sizes, reorder level...) is added to the other factory's Store with 0
-- stock and no value, unless it already has one by that name. A Store ->
-- Store issue of it then lands on that material when the receiving Store
-- accepts (accept_store_transfer), as before.
-- Supplier, brand and the product it makes stay blank on the copy (they are
-- per factory); its code too when the other factory already uses that code.
-- Jos keeps its own materials. Nothing else changes.
-- Paste into the Supabase SQL Editor (choose "run without RLS" if asked).
-- ============================================================================

DROP TRIGGER IF EXISTS raw_materials_lugbe_to_kubwa ON public.raw_materials;
DROP FUNCTION IF EXISTS public._lugbe_material_to_kubwa();

CREATE OR REPLACE FUNCTION public._material_to_other_store()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $fn$
DECLARE
  v_kubwa uuid := (SELECT id FROM factories WHERE code = 'water');
  v_lugbe uuid := (SELECT id FROM factories WHERE code = 'lugbe');
  v_other uuid;
BEGIN
  v_other := CASE NEW.factory_id WHEN v_kubwa THEN v_lugbe WHEN v_lugbe THEN v_kubwa END;
  -- The copy itself finds the original already there, so nothing loops.
  IF v_other IS NULL
     OR EXISTS (SELECT 1 FROM raw_materials m
                 WHERE m.factory_id = v_other AND lower(btrim(m.name)) = lower(btrim(NEW.name))) THEN
    RETURN NEW;
  END IF;

  INSERT INTO raw_materials
  SELECT (jsonb_populate_record(NULL::raw_materials, to_jsonb(NEW) || jsonb_build_object(
    'id', gen_random_uuid(), 'factory_id', v_other,
    'category_id', (SELECT c2.id FROM material_categories c1
                      JOIN material_categories c2 ON c2.factory_id = v_other AND lower(c2.name) = lower(c1.name)
                     WHERE c1.id = NEW.category_id LIMIT 1),
    'brand_id', NULL, 'supplier_id', NULL, 'output_product_id', NULL,
    'material_code', CASE WHEN NEW.material_code IS NOT NULL
                           AND NOT EXISTS (SELECT 1 FROM raw_materials m WHERE m.factory_id = v_other
                                             AND upper(m.material_code) = upper(NEW.material_code))
                          THEN NEW.material_code END,
    'current_stock', 0, 'current_value', 0, 'opening_stock', 0,
    'created_at', now(), 'updated_at', now()))).*;

  INSERT INTO audit_logs(user_id, factory_id, action, entity, entity_id, new_value)
  VALUES (auth.uid(), v_other, 'material_added_from_other_store', 'raw_materials', NEW.id::text,
          jsonb_build_object('name', NEW.name, 'unit', NEW.unit,
                             'from_factory', (SELECT name FROM factories WHERE id = NEW.factory_id),
                             'reason', 'Added in the other factory''s Store; set up here with 0 stock (user, 10 Dec 2026)'));
  RETURN NEW;
END;
$fn$;
REVOKE ALL ON FUNCTION public._material_to_other_store() FROM PUBLIC, anon, authenticated;

DROP TRIGGER IF EXISTS raw_materials_to_other_store ON public.raw_materials;
CREATE TRIGGER raw_materials_to_other_store AFTER INSERT ON public.raw_materials
  FOR EACH ROW EXECUTE FUNCTION public._material_to_other_store();
