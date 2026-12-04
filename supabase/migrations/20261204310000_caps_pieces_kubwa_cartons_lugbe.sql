-- ============================================================================
-- Caps: Kubwa counts in Pieces, Lugbe in Cartons; issues between them convert;
-- the "Bottle Cap" record (325,000 in / 325,000 out, now 0) cleared
-- ----------------------------------------------------------------------------
-- User (2026-12-04): "all bottle caps should be in cartons ... so that when
-- kubwa store send stocks to lugbe, it will be converted to cartons from
-- pieces"; asked: Kubwa keeps Pieces, Lugbe Cartons, pieces per carton set
-- per cap type. And "clear off these record from the system": Store list,
-- Bottle Cap (Carton), 0 opening, 325,000 in, 325,000 out, 0 closing.
--
-- 1. Caps (a material named or categorised "cap"/"caps"): Lugbe -> 'Carton',
--    Kubwa -> 'Piece' (20261204300000 had made Kubwa's Carton too -- put
--    back; unit label only, quantities unchanged). Kept that way by the
--    trigger for new / renamed caps.
-- 2. issue_raw_material (as 20261204250000): an issue from a piece-counted
--    cap to a carton-counted one in the other factory arrives as
--    pieces / pieces-per-carton cartons (cost x pieces-per-carton), and the
--    reverse multiplies. Pieces per carton = the piece side's pieces_per_bag
--    ("Pieces per carton" on Edit); the issue is refused until it is set.
--    store_transfer_receipts keeps what left the sender (source_quantity /
--    source_unit_cost), so Send back returns exactly that; the Store card
--    shows each side in its own unit.
-- 3. Every material named just "Bottle Cap" (either factory) at 0 in stock is
--    deleted with all its lines (and any Store -> Store / QC receipts of it).
-- Shows a result table. Audit-logged. Safe to run again.
-- ============================================================================

-- ---------------------------------------------------------------- 1. caps units
-- A cap = "cap"/"caps" as a word in the NAME, not granules / seals /
-- sleeves / labels for making or dressing caps (20261204300000 also matched
-- the category, so "Cap Production" granules and "Dispenser Cap Seal /
-- Shrink Sleeve" were made Carton -- put back below).
CREATE TEMP TABLE IF NOT EXISTS _old_cap_rule AS
SELECT rm.id FROM raw_materials rm
 WHERE COALESCE(rm.name, '') ~* '\mcaps?\M' OR COALESCE(rm.category, '') ~* '\mcaps?\M'
    OR COALESCE((SELECT name FROM material_categories WHERE id = rm.category_id), '') ~* '\mcaps?\M';

CREATE OR REPLACE FUNCTION public._is_cap_material(p_name text, p_category_id uuid, p_category text)
RETURNS boolean LANGUAGE sql STABLE SET search_path = public AS $f$
  SELECT COALESCE(p_name, '') ~* '\mcaps?\M'
     AND COALESCE(p_name, '') !~* 'granule|resin|master\s*batch|seal|sleeve|shrink|label|logo|film';
$f$;

CREATE OR REPLACE FUNCTION public._raw_material_caps_in_cartons()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE v_code text := (SELECT code FROM factories WHERE id = NEW.factory_id);
BEGIN
  IF public._is_cap_material(NEW.name, NEW.category_id, NEW.category) THEN
    IF v_code = 'lugbe' THEN
      NEW.unit := 'Carton';
    ELSIF v_code = 'water' THEN
      NEW.unit := 'Piece';
    END IF;
  END IF;
  RETURN NEW;
END;
$$;

INSERT INTO public.units_of_measure (name, code) VALUES ('Piece', 'PIECE') ON CONFLICT DO NOTHING;

CREATE TEMP TABLE IF NOT EXISTS _undo_report(n serial, what text, detail text) ON COMMIT PRESERVE ROWS;
TRUNCATE _undo_report;

WITH changed AS (
  UPDATE raw_materials rm
     SET unit = CASE f.code WHEN 'lugbe' THEN 'Carton' ELSE 'Piece' END, updated_at = now()
    FROM raw_materials old, factories f
   WHERE old.id = rm.id AND f.id = rm.factory_id AND f.code IN ('water', 'lugbe')
     AND public._is_cap_material(rm.name, rm.category_id, rm.category)
     AND rm.unit IS DISTINCT FROM CASE f.code WHEN 'lugbe' THEN 'Carton' ELSE 'Piece' END
  RETURNING rm.factory_id, rm.name, old.unit AS old_unit, rm.unit AS new_unit, rm.current_stock
)
INSERT INTO _undo_report(what, detail)
SELECT 'Cap unit: ' || (SELECT replace(name, ' Factory', '') FROM factories WHERE id = c.factory_id) || ' ' || c.name,
       COALESCE(c.old_unit, '—') || ' → ' || c.new_unit || ' (stock ' || trim_scale(c.current_stock) || ', not changed)'
  FROM changed c;

INSERT INTO _undo_report(what, detail)
SELECT 'Check: Lugbe ' || rm.name, 'has ' || trim_scale(rm.pieces_per_bag) || ' pieces per carton set -- its stock ' || trim_scale(rm.current_stock) || ' may still be pieces; adjust it to cartons if so'
  FROM raw_materials rm JOIN factories f ON f.id = rm.factory_id
 WHERE f.code = 'lugbe' AND public._is_cap_material(rm.name, rm.category_id, rm.category) AND COALESCE(rm.pieces_per_bag, 0) > 0;
INSERT INTO _undo_report(what, detail)
SELECT 'Set pieces per carton: Kubwa ' || rm.name, 'not set yet -- Edit it in Kubwa Store, or issuing it to Lugbe is refused'
  FROM raw_materials rm JOIN factories f ON f.id = rm.factory_id
 WHERE f.code = 'water' AND public._is_cap_material(rm.name, rm.category_id, rm.category) AND COALESCE(rm.pieces_per_bag, 0) = 0
   AND rm.name !~* '^\s*bottle\s*caps?\s*$';

-- Not caps, but made Carton by 20261204300000: units put back.
WITH back AS (
  UPDATE raw_materials rm
     SET unit = CASE WHEN rm.name ~* 'granule|resin|master\s*batch' THEN 'Kilogram' ELSE 'Piece' END, updated_at = now()
    FROM factories f
   WHERE f.id = rm.factory_id AND f.code IN ('water', 'lugbe')
     AND rm.id IN (SELECT id FROM _old_cap_rule)
     AND NOT public._is_cap_material(rm.name, rm.category_id, rm.category)
     AND rm.unit = 'Carton'
     AND rm.name ~* 'granule|resin|master\s*batch|seal|sleeve|shrink'
  RETURNING rm.factory_id, rm.name, rm.unit
)
INSERT INTO _undo_report(what, detail)
SELECT 'Not a cap, unit put back: ' || (SELECT replace(name, ' Factory', '') FROM factories WHERE id = b.factory_id) || ' ' || b.name,
       'Carton → ' || b.unit
  FROM back b;
INSERT INTO _undo_report(what, detail)
SELECT 'Check unit: ' || (SELECT replace(name, ' Factory', '') FROM factories WHERE id = rm.factory_id) || ' ' || rm.name,
       'not a cap, but shows Carton -- edit its unit if Carton is wrong'
  FROM raw_materials rm JOIN factories f ON f.id = rm.factory_id
 WHERE f.code IN ('water', 'lugbe') AND rm.id IN (SELECT id FROM _old_cap_rule)
   AND NOT public._is_cap_material(rm.name, rm.category_id, rm.category) AND rm.unit = 'Carton';

-- ---------------------------------------------------------------- 2. conversion
ALTER TABLE public.store_transfer_receipts ADD COLUMN IF NOT EXISTS source_quantity numeric;
ALTER TABLE public.store_transfer_receipts ADD COLUMN IF NOT EXISTS source_unit_cost numeric;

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
  v_dqty numeric;
  v_dcost numeric;
  v_factor numeric;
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
    IF v_to_dept IS NULL OR v_to_dept NOT IN ('quality_control', 'production', 'store') THEN
      RAISE EXCEPTION 'Pick that factory''s Quality Control, Production Manager or Store';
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
      -- A named PM / QC / Store person of the receiving factory.
      IF NOT (CASE WHEN v_to_dept = 'store' THEN public._is_store_person(v_to_user)
                  ELSE public._issue_department_member(v_to_user, v_to_dept) END)
         OR COALESCE((SELECT active_factory_id FROM profiles WHERE id = v_to_user),
                     (SELECT id FROM factories WHERE code = 'water'))
            IS DISTINCT FROM (SELECT id FROM factories WHERE code = v_to_code) THEN
        RAISE EXCEPTION 'That person is not % of %',
          CASE v_to_dept WHEN 'production' THEN 'a Production Manager' WHEN 'store' THEN 'in the Store'
                         ELSE 'in Quality Control' END,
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
                                    WHEN 'store' THEN ' — Store'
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

    -- Caps: Kubwa counts them in pieces, Lugbe in cartons (user, 2026-12-04).
    -- What arrives is converted with the pieces per carton set on the cap
    -- (pieces_per_bag of the piece-counted side).
    v_dqty := v_qty;
    v_dcost := v_move_cost;
    IF COALESCE(v_material.unit, '') ~* '^\s*pieces?\s*$' AND COALESCE(v_dst.unit, '') ~* '^\s*cartons?\s*$' THEN
      v_factor := COALESCE(NULLIF(v_material.pieces_per_bag, 0), NULLIF(v_dst.pieces_per_bag, 0));
      IF v_factor IS NULL THEN
        RAISE EXCEPTION 'Set the pieces per carton on % (Edit) before issuing it to %', v_material.name, v_dest_name;
      END IF;
      v_dqty := round(v_qty / v_factor, 4);
      v_dcost := v_move_cost * v_factor;
    ELSIF COALESCE(v_material.unit, '') ~* '^\s*cartons?\s*$' AND COALESCE(v_dst.unit, '') ~* '^\s*pieces?\s*$' THEN
      v_factor := COALESCE(NULLIF(v_dst.pieces_per_bag, 0), NULLIF(v_material.pieces_per_bag, 0));
      IF v_factor IS NULL THEN
        RAISE EXCEPTION 'Set the pieces per carton on % in % (Edit) before issuing it there', v_dst.name, v_dest_name;
      END IF;
      v_dqty := v_qty * v_factor;
      v_dcost := v_move_cost / v_factor;
    END IF;

    -- To that factory's Store: waits there until its Store accepts it
    -- (accept_store_transfer) or sends it back (reject_store_transfer).
    IF v_to_dept = 'store' THEN
      INSERT INTO store_transfer_receipts(factory_id, material_id, from_factory_id, source_material_id,
                                          source_movement_id, quantity, unit_cost, reference, note,
                                          issued_to_user, issued_by, source_quantity, source_unit_cost)
      VALUES (v_dest, v_dst.id, v_material.factory_id, v_material_id,
              (SELECT id FROM raw_material_movements WHERE material_id = v_material_id AND user_id = v_uid
                ORDER BY created_at DESC LIMIT 1),
              v_dqty, v_dcost, v_reference, v_note, v_to_user, v_uid, v_qty, v_move_cost);
      RETURN jsonb_build_object('material_id', v_material_id, 'destination_material_id', v_dst.id,
                                'waiting_for_store', true);
    END IF;

    INSERT INTO raw_material_movements(factory_id, material_id, movement_type, quantity, unit_cost, reference, reason, user_id,
                                       quantity_before, quantity_after)
    VALUES (v_dest, v_dst.id, 'transferred', v_dqty, v_dcost, v_reference,
            'Received from ' || v_src_name || ' Store'
              || CASE WHEN v_collected_by IS NOT NULL THEN ' — collected by ' || v_collected_by ELSE '' END,
            v_uid, v_dst.current_stock, v_dst.current_stock + v_dqty);

    INSERT INTO raw_material_movements(factory_id, material_id, movement_type, quantity, unit_cost, reference, reason, user_id,
                                       quantity_before, quantity_after, issued_to_department, issued_to_user)
    VALUES (v_dest, v_dst.id,
            CASE v_to_dept WHEN 'production' THEN 'used_for_production'::movement_type ELSE 'issued'::movement_type END,
            v_dqty, v_dcost, v_reference,
            CASE v_to_dept WHEN 'production' THEN 'Issued to Production Manager' ELSE 'Issued to Quality Control' END
              || COALESCE(' — ' || (SELECT COALESCE(NULLIF(full_name, ''), email) FROM profiles WHERE id = v_to_user), '')
              || ' — from ' || v_src_name || ' Store' || COALESCE(': ' || v_note, ''),
            v_uid, v_dst.current_stock + v_dqty, v_dst.current_stock, v_to_dept, v_to_user);

    UPDATE raw_materials SET updated_at = now() WHERE id = v_dst.id;
  END IF;

  RETURN jsonb_build_object('material_id', v_material_id, 'destination_material_id', v_dst.id,
                            'lugbe_material_id', CASE WHEN v_to_code = 'lugbe' THEN v_dst.id END);
END;
$$;
REVOKE ALL ON FUNCTION public.issue_raw_material(jsonb) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.issue_raw_material(jsonb) TO authenticated;

CREATE OR REPLACE FUNCTION public.reject_store_transfer(p_id uuid, p_reason text)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE
  v_uid uuid := auth.uid();
  v_reason text := btrim(COALESCE(p_reason, ''));
  v_r store_transfer_receipts%ROWTYPE;
  v_src raw_materials%ROWTYPE;
  v_here text;
BEGIN
  IF NOT public.has_permission(v_uid, 'raw-materials'::module_key, 'write'::action_key) THEN
    RAISE EXCEPTION 'Only the Store decides on stock from the other factory''s Store';
  END IF;
  IF length(v_reason) < 3 THEN RAISE EXCEPTION 'Give the reason for sending it back'; END IF;
  SELECT * INTO v_r FROM store_transfer_receipts WHERE id = p_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Issue not found'; END IF;
  IF NOT public._works_in_factory(v_uid, v_r.factory_id) THEN RAISE EXCEPTION 'Insufficient permissions'; END IF;
  IF v_r.status <> 'pending' THEN RAISE EXCEPTION 'This issue is already %', v_r.status; END IF;
  IF v_r.issued_by = v_uid THEN RAISE EXCEPTION 'You issued this stock -- the receiving Store decides'; END IF;

  v_here := (SELECT replace(name, ' Factory', '') FROM factories WHERE id = v_r.factory_id);
  SELECT * INTO v_src FROM raw_materials WHERE id = v_r.source_material_id FOR UPDATE;
  UPDATE raw_materials
     SET current_stock = current_stock + COALESCE(v_r.source_quantity, v_r.quantity),
         current_value = current_value + COALESCE(v_r.source_quantity, v_r.quantity) * COALESCE(v_r.source_unit_cost, v_r.unit_cost),
         updated_at = now()
   WHERE id = v_r.source_material_id;
  INSERT INTO raw_material_movements(factory_id, material_id, movement_type, quantity, unit_cost, reference, reason, user_id,
                                     quantity_before, quantity_after)
  VALUES (v_r.from_factory_id, v_r.source_material_id, 'returned', COALESCE(v_r.source_quantity, v_r.quantity), COALESCE(v_r.source_unit_cost, v_r.unit_cost), v_r.reference,
          'Sent back by ' || v_here || ' Store: ' || v_reason,
          v_uid, v_src.current_stock, v_src.current_stock + COALESCE(v_r.source_quantity, v_r.quantity));
  UPDATE store_transfer_receipts
     SET status = 'rejected', responded_by = v_uid, responded_at = now(), response_note = v_reason
   WHERE id = p_id;
  INSERT INTO audit_logs(user_id, factory_id, action, entity, entity_id, new_value)
  VALUES (v_uid, v_r.factory_id, 'reject_store_transfer', 'store_transfer_receipts', p_id::text,
          jsonb_build_object('material', v_src.name, 'quantity', v_r.quantity, 'reason', v_reason,
                             'back_in_sending_store', v_src.current_stock + COALESCE(v_r.source_quantity, v_r.quantity)));
  RETURN jsonb_build_object('id', p_id, 'rejected', true);
END;
$$;
REVOKE ALL ON FUNCTION public.reject_store_transfer(uuid, text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.reject_store_transfer(uuid, text) TO authenticated;

-- Incoming and outgoing, newest first.
CREATE OR REPLACE FUNCTION public.store_transfers(p_factory uuid)
RETURNS TABLE(id uuid, direction text, other_factory text, material text, unit text, quantity numeric,
              reference text, note text, issued_at timestamptz, issued_by text, issued_to text,
              status text, responded_by text, responded_at timestamptz, response_note text)
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public AS $$
#variable_conflict use_column
BEGIN
  IF NOT public.has_permission(auth.uid(), 'raw-materials'::module_key, 'view'::action_key)
     OR NOT public._works_in_factory(auth.uid(), p_factory) THEN
    RAISE EXCEPTION 'Insufficient permissions';
  END IF;
  RETURN QUERY
  SELECT r.id, CASE WHEN r.factory_id = p_factory THEN 'in' ELSE 'out' END,
         replace(f.name, ' Factory', '')::text, m.name::text, m.unit::text,
         CASE WHEN r.factory_id = p_factory THEN r.quantity ELSE COALESCE(r.source_quantity, r.quantity) END, r.reference, r.note,
         r.issued_at,
         COALESCE(NULLIF(ib.full_name, ''), ib.email)::text,
         COALESCE(NULLIF(it.full_name, ''), it.email)::text,
         r.status,
         COALESCE(NULLIF(rb.full_name, ''), rb.email)::text, r.responded_at, r.response_note
    FROM store_transfer_receipts r
    JOIN raw_materials m ON m.id = CASE WHEN r.factory_id = p_factory THEN r.material_id ELSE r.source_material_id END
    JOIN factories f ON f.id = CASE WHEN r.factory_id = p_factory THEN r.from_factory_id ELSE r.factory_id END
    LEFT JOIN profiles ib ON ib.id = r.issued_by
    LEFT JOIN profiles it ON it.id = r.issued_to_user
    LEFT JOIN profiles rb ON rb.id = r.responded_by
   WHERE (r.factory_id = p_factory OR r.from_factory_id = p_factory)
     AND (r.status = 'pending' OR r.issued_at > now() - interval '60 days')
   ORDER BY (r.status = 'pending' AND r.factory_id = p_factory) DESC, r.issued_at DESC;
END;
$$;
REVOKE ALL ON FUNCTION public.store_transfers(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.store_transfers(uuid) TO authenticated;

-- ---------------------------------------------------------------- 3. "Bottle Cap" record
DO $$
DECLARE
  m raw_materials%ROWTYPE;
  v_lines jsonb;
  v_n int := 0;
BEGIN
  FOR m IN SELECT rm.* FROM raw_materials rm JOIN factories f ON f.id = rm.factory_id
            WHERE f.code IN ('water', 'lugbe') AND rm.name ~* '^\s*bottle\s*caps?\s*$'
              AND COALESCE(rm.current_stock, 0) = 0 LOOP
    SELECT COALESCE(jsonb_agg(to_jsonb(x) ORDER BY x.created_at), '[]'::jsonb) INTO v_lines
      FROM raw_material_movements x WHERE x.material_id = m.id;
    BEGIN
      DELETE FROM qc_store_receipts WHERE material_id = m.id;
      DELETE FROM store_transfer_receipts WHERE material_id = m.id OR source_material_id = m.id;
      DELETE FROM raw_materials WHERE id = m.id;  -- its lines go with it
      INSERT INTO audit_logs(user_id, factory_id, action, entity, entity_id, old_value, new_value)
      VALUES (auth.uid(), m.factory_id, 'delete_raw_material', 'raw_materials', m.id::text,
              jsonb_build_object('material', to_jsonb(m), 'lines', v_lines),
              jsonb_build_object('reason', 'Bottle Cap record cleared (user, 2026-12-04)'));
      INSERT INTO _undo_report(what, detail)
      VALUES ('DELETED: ' || (SELECT replace(name, ' Factory', '') FROM factories WHERE id = m.factory_id) || ' ' || m.name,
              jsonb_array_length(v_lines) || ' line(s) removed with it');
      INSERT INTO _undo_report(what, detail)
      SELECT '   line ' || to_char((l->>'created_at')::timestamptz AT TIME ZONE 'Africa/Lagos', 'DD Mon HH24:MI'),
             (l->>'movement_type') || ' ' || (l->>'quantity') || ' — ' || COALESCE(l->>'reason', '')
        FROM jsonb_array_elements(v_lines) l;
      v_n := v_n + 1;
    EXCEPTION WHEN foreign_key_violation THEN
      INSERT INTO _undo_report(what, detail) VALUES ('NOT deleted: ' || m.name, 'still linked to other records: ' || SQLERRM);
    END;
  END LOOP;
  IF v_n = 0 AND NOT EXISTS (SELECT 1 FROM _undo_report WHERE what LIKE '%Bottle Cap%' AND what NOT LIKE 'Cap unit%') THEN
    INSERT INTO _undo_report(what, detail) VALUES ('Bottle Cap: nothing to delete', 'No "Bottle Cap" material at 0 (already done)');
  END IF;
END $$;

NOTIFY pgrst, 'reload schema';

SELECT what, detail FROM _undo_report ORDER BY n;
