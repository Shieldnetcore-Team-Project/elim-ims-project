-- ============================================================================
-- Bottle caps in Cartons; the sent-back 250 New Jug Store issue cleared
-- ----------------------------------------------------------------------------
-- User (2026-12-04): "all bottle caps should be in cartons (units) and clear
-- this off the system: 12/04/2026 05:38 PM, To Kubwa Store, New Jug, 250
-- Bottle, STELLA DAUDA to Joy Oladayo -- Sent back, Admin 05:44 PM, wrongly
-- issued".
--
-- 1. Caps: every Store material (Kubwa and Lugbe) named or categorised as a
--    cap ("cap" / "caps" as a word) gets unit 'Carton' -- the unit label only;
--    quantities are not changed. New or renamed cap materials are kept in
--    Carton by a trigger.
-- 2. The Lugbe -> Kubwa Store issue of 250 New Jug on 4 Dec, sent back by
--    Kubwa: the jugs are already back in Lugbe Store, so only the record goes
--    -- the waiting/sent-back receipt, Lugbe's 'issued' line and its 'Sent
--    back by Kubwa Store' line. Stock is not touched. Kubwa's New Jug
--    material is removed only if this issue created it and it is empty and
--    unused.
-- Shows a result table. Audit-logged. Safe to run again.
-- ============================================================================

-- ---------------------------------------------------------------- caps
CREATE OR REPLACE FUNCTION public._is_cap_material(p_name text, p_category_id uuid, p_category text)
RETURNS boolean LANGUAGE sql STABLE SET search_path = public AS $$
  SELECT COALESCE(p_name, '') ~* '\mcaps?\M'
      OR COALESCE(p_category, '') ~* '\mcaps?\M'
      OR COALESCE((SELECT name FROM material_categories WHERE id = p_category_id), '') ~* '\mcaps?\M';
$$;

CREATE OR REPLACE FUNCTION public._raw_material_caps_in_cartons()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
BEGIN
  IF public._is_cap_material(NEW.name, NEW.category_id, NEW.category) THEN
    NEW.unit := 'Carton';
  END IF;
  RETURN NEW;
END;
$$;
DROP TRIGGER IF EXISTS trg_raw_material_caps_in_cartons ON public.raw_materials;
CREATE TRIGGER trg_raw_material_caps_in_cartons BEFORE INSERT OR UPDATE OF name, unit, category_id, category
  ON public.raw_materials FOR EACH ROW EXECUTE FUNCTION public._raw_material_caps_in_cartons();

INSERT INTO public.units_of_measure (name, code) VALUES ('Carton', 'CARTON') ON CONFLICT DO NOTHING;

CREATE TEMP TABLE IF NOT EXISTS _undo_report(n serial, what text, detail text) ON COMMIT PRESERVE ROWS;
TRUNCATE _undo_report;

WITH changed AS (
  UPDATE raw_materials rm SET unit = 'Carton', updated_at = now()
    FROM raw_materials old
   WHERE old.id = rm.id
     AND rm.factory_id IN (SELECT id FROM factories WHERE code IN ('water', 'lugbe'))
     AND public._is_cap_material(rm.name, rm.category_id, rm.category)
     AND rm.unit IS DISTINCT FROM 'Carton'
  RETURNING rm.id, rm.factory_id, rm.name, old.unit AS old_unit, rm.current_stock
)
INSERT INTO _undo_report(what, detail)
SELECT 'Caps → Carton: ' || (SELECT replace(name, ' Factory', '') FROM factories WHERE id = c.factory_id) || ' ' || c.name,
       'was ' || COALESCE(c.old_unit, '—') || ', now Carton (stock ' || trim_scale(c.current_stock) || ')'
  FROM changed c;

INSERT INTO _undo_report(what, detail)
SELECT 'Caps already Carton: ' || (SELECT replace(name, ' Factory', '') FROM factories WHERE id = rm.factory_id) || ' ' || rm.name,
       'stock ' || trim_scale(rm.current_stock) || ' Carton'
  FROM raw_materials rm
 WHERE rm.factory_id IN (SELECT id FROM factories WHERE code IN ('water', 'lugbe'))
   AND public._is_cap_material(rm.name, rm.category_id, rm.category)
   AND NOT EXISTS (SELECT 1 FROM _undo_report r WHERE r.what LIKE '%' || rm.name);

-- ---------------------------------------------------------------- sent-back New Jug issue
DO $$
DECLARE
  v_l uuid := (SELECT id FROM factories WHERE code = 'lugbe');
  v_k uuid := (SELECT id FROM factories WHERE code = 'water');
  r store_transfer_receipts%ROWTYPE;
  v_out raw_material_movements%ROWTYPE;
  v_back raw_material_movements%ROWTYPE;
  v_n int := 0;
BEGIN
  FOR r IN SELECT t.* FROM store_transfer_receipts t JOIN raw_materials rm ON rm.id = t.source_material_id
            WHERE t.from_factory_id = v_l AND t.factory_id = v_k AND t.status = 'rejected'
              AND t.quantity = 250 AND rm.name ~* '\mnew\s*jugs?\M'
              AND (t.issued_at AT TIME ZONE 'Africa/Lagos')::date = DATE '2026-12-04' LOOP
    v_out := NULL; v_back := NULL;
    SELECT * INTO v_out FROM raw_material_movements WHERE id = r.source_movement_id;
    SELECT * INTO v_back FROM raw_material_movements
     WHERE factory_id = v_l AND material_id = r.source_material_id AND movement_type = 'returned'
       AND quantity = r.quantity AND reason ~ '^Sent back by .* Store'
       AND abs(extract(epoch FROM created_at - COALESCE(r.responded_at, created_at))) < 120
     ORDER BY created_at LIMIT 1;

    IF v_out.id IS NOT NULL AND v_back.id IS NULL THEN
      -- Sent back but no 'returned' line: stock state unclear -- leave it.
      INSERT INTO _undo_report(what, detail)
      VALUES ('NOT cleared: New Jug 250 ' || to_char(r.issued_at AT TIME ZONE 'Africa/Lagos', 'DD Mon HH24:MI'),
              'its "Sent back" line in Lugbe Store was not found — nothing changed');
      CONTINUE;
    END IF;

    DELETE FROM store_transfer_receipts WHERE id = r.id;
    DELETE FROM raw_material_movements WHERE id IN (v_out.id, v_back.id);
    -- Kubwa's New Jug, if this issue created it and it is empty and unused.
    IF NOT EXISTS (SELECT 1 FROM raw_material_movements WHERE material_id = r.material_id)
       AND NOT EXISTS (SELECT 1 FROM store_transfer_receipts WHERE material_id = r.material_id OR source_material_id = r.material_id)
       AND NOT EXISTS (SELECT 1 FROM qc_store_receipts WHERE material_id = r.material_id)
       AND (SELECT COALESCE(current_stock, 0) = 0 AND COALESCE(opening_stock, 0) = 0
                   AND abs(extract(epoch FROM created_at - r.issued_at)) < 120
              FROM raw_materials WHERE id = r.material_id) THEN
      BEGIN
        DELETE FROM raw_materials WHERE id = r.material_id;
      EXCEPTION WHEN foreign_key_violation THEN NULL;
      END;
    END IF;

    INSERT INTO audit_logs(user_id, factory_id, action, entity, entity_id, old_value, new_value)
    VALUES (auth.uid(), v_l, 'clear_store_transfer', 'store_transfer_receipts', r.id::text,
            jsonb_build_object('receipt', to_jsonb(r), 'issued_line', to_jsonb(v_out), 'sent_back_line', to_jsonb(v_back)),
            jsonb_build_object('reason', 'Wrongly issued, sent back -- record cleared (user, 2026-12-04)'));
    INSERT INTO _undo_report(what, detail)
    VALUES ('CLEARED: New Jug 250 ' || to_char(r.issued_at AT TIME ZONE 'Africa/Lagos', 'DD Mon HH24:MI') || ' to Kubwa Store (sent back)',
            'record removed; Lugbe Store New Jug stock unchanged at '
              || trim_scale((SELECT current_stock FROM raw_materials WHERE id = r.source_material_id)));
    v_n := v_n + 1;
  END LOOP;
  IF v_n = 0 AND NOT EXISTS (SELECT 1 FROM _undo_report WHERE what LIKE '%New Jug%') THEN
    INSERT INTO _undo_report(what, detail)
    VALUES ('New Jug issue: nothing to clear', 'No sent-back Lugbe → Kubwa Store issue of 250 New Jug on 4 Dec is on record (already done)');
  END IF;
END $$;

NOTIFY pgrst, 'reload schema';

SELECT what, detail FROM _undo_report ORDER BY n;
