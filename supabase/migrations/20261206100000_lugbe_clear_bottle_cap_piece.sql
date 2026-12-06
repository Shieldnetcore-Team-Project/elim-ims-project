-- ============================================================================
-- Lugbe Store: "Bottle Cap (Piece)" cleared to zero
-- ----------------------------------------------------------------------------
-- User (2026-12-06), on Lugbe Store Report, December 2026, row "Bottle Cap
-- (Piece) -- Opening 0, Qty In 325,000, Issued Out 325,000, Closing 0":
-- "please remove this quantity of this item and make it zero in quantity in
-- (store) lugbe".
--
-- Lugbe only (Kubwa untouched). For Lugbe's material named exactly "Bottle
-- Cap" (the Carton caps -- BOTTLE CAP (PANAR) 29MM etc. -- are not touched):
--   * every movement line of it from 1 Dec 2026 is deleted (the 325,000 in
--     and the 325,000 out), with any QC Received from Store row on those
--     lines; so the row leaves the Store Report;
--   * its stock and value are set to 0.
-- The material itself stays (at 0). Refused (nothing changed, row says why)
-- if more than one Lugbe material is named "Bottle Cap", or if QC already
-- used caps it confirmed from these lines.
-- Shows a result table. Audit-logged. Safe to run again.
-- ============================================================================

CREATE TEMP TABLE IF NOT EXISTS _cap_report(n serial, what text, detail text) ON COMMIT PRESERVE ROWS;
TRUNCATE _cap_report;

DO $$
DECLARE
  v_l uuid := (SELECT id FROM factories WHERE code = 'lugbe');
  v_n int;
  v_m raw_materials%ROWTYPE;
  v_ids uuid[];
  v_qc_conf numeric;
  v_qc_used numeric;
  v_lines jsonb;
  r record;
BEGIN
  IF v_l IS NULL THEN INSERT INTO _cap_report(what, detail) VALUES ('Skipped', 'no Lugbe factory'); RETURN; END IF;

  SELECT count(*) INTO v_n FROM raw_materials
   WHERE factory_id = v_l AND btrim(name) ~* '^bottle\s+caps?$';
  IF v_n <> 1 THEN
    INSERT INTO _cap_report(what, detail)
    VALUES ('NOT changed', v_n || ' Lugbe materials are named "Bottle Cap": '
            || COALESCE((SELECT string_agg(name || ' (' || COALESCE(unit, '?') || ', stock ' || trim_scale(current_stock) || ')', '; ')
                           FROM raw_materials WHERE factory_id = v_l AND btrim(name) ~* '^bottle\s+caps?$'), 'none'));
    RETURN;
  END IF;
  SELECT * INTO v_m FROM raw_materials
   WHERE factory_id = v_l AND btrim(name) ~* '^bottle\s+caps?$' FOR UPDATE;

  SELECT array_agg(id) INTO v_ids FROM raw_material_movements
   WHERE material_id = v_m.id AND created_at >= TIMESTAMPTZ '2026-12-01 00:00+01';

  -- QC must not have used caps it confirmed from these lines.
  SELECT COALESCE(SUM(quantity), 0) INTO v_qc_conf FROM qc_store_receipts
   WHERE movement_id = ANY (COALESCE(v_ids, '{}')) AND status = 'confirmed';
  SELECT COALESCE(SUM(quantity), 0) INTO v_qc_used FROM qc_store_usage WHERE material_id = v_m.id;
  IF v_qc_conf > 0 AND v_qc_used > 0 THEN
    INSERT INTO _cap_report(what, detail)
    VALUES ('NOT changed', format('Quality Control confirmed %s and already used %s of these caps',
                                  trim_scale(v_qc_conf), trim_scale(v_qc_used)));
    RETURN;
  END IF;

  FOR r IN SELECT m.*, (SELECT COALESCE(NULLIF(full_name, ''), email) FROM profiles WHERE id = m.user_id) AS who
             FROM raw_material_movements m WHERE m.id = ANY (COALESCE(v_ids, '{}')) ORDER BY m.created_at LOOP
    INSERT INTO _cap_report(what, detail)
    VALUES ('Removed: ' || r.movement_type || ' ' || trim_scale(r.quantity) || ' ' || COALESCE(v_m.unit, ''),
            to_char(r.created_at AT TIME ZONE 'Africa/Lagos', 'DD-MM-YYYY HH24:MI')
            || ' -- ' || COALESCE(r.reference, '') || ' ' || COALESCE(r.reason, '')
            || COALESCE(' -- to ' || r.issued_to_department, '') || COALESCE(' -- by ' || r.who, ''));
  END LOOP;

  SELECT COALESCE(jsonb_agg(to_jsonb(m)), '[]'::jsonb) INTO v_lines
    FROM raw_material_movements m WHERE m.id = ANY (COALESCE(v_ids, '{}'));

  IF v_ids IS NOT NULL THEN
    DELETE FROM qc_store_receipts WHERE movement_id = ANY (v_ids);
    DELETE FROM raw_material_movements WHERE id = ANY (v_ids);
  END IF;
  UPDATE raw_materials SET current_stock = 0, current_value = 0, updated_at = now() WHERE id = v_m.id;

  INSERT INTO _cap_report(what, detail)
  VALUES ('Lugbe ' || v_m.name || ' (' || COALESCE(v_m.unit, '') || ')',
          'stock was ' || trim_scale(COALESCE(v_m.current_stock, 0)) || ', now 0; '
          || COALESCE(array_length(v_ids, 1), 0) || ' line(s) removed');

  INSERT INTO audit_logs(user_id, factory_id, action, entity, entity_id, old_value, new_value)
  VALUES (auth.uid(), v_l, 'clear_store_material', 'raw_materials', v_m.id::text,
          jsonb_build_object('name', v_m.name, 'stock', v_m.current_stock, 'value', v_m.current_value, 'lines', v_lines),
          jsonb_build_object('stock', 0, 'reason', 'User 2026-12-06: remove Bottle Cap (Piece) 325,000 in / out, make it zero (Lugbe Store)'));
END $$;

SELECT n AS "#", what AS "What", detail AS "Detail" FROM _cap_report ORDER BY n;
