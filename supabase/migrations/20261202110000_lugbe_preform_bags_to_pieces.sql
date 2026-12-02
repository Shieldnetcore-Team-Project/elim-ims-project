-- ============================================================================
-- Lugbe Store: preform stock entered in bags -> kept in pieces
-- ----------------------------------------------------------------------------
-- User (2026-12-02): the Lugbe Store could not issue preforms to QC. The page
-- shows e.g. "0 bags + 64 pcs / 64 Bag": those preforms are registered in
-- unit Bag and their stock (64, 694, 507 ...) is a count of BAGS, but a
-- preform with a bag size is kept in PIECES everywhere (Store issue in bags
-- -> pieces, QC blowing, PM), so issuing 19 bags (27,360 pcs) was refused
-- against "64".
--
-- For each Lugbe preform (is_preform or "preform" in the name) whose unit is
-- Bag/Bags and which has a bag size (pieces_per_bag):
--   stock x pieces per bag    opening_stock, current_stock, and the Store
--                             ledger rows (quantity, before, after)
--   cost / pieces per bag     unit_cost on the material and its ledger rows,
--                             so the stock value does not change
--   unit -> Piece             the Store page then shows "64 bags" with the
--                             pieces under it, and issues in bags as usual
-- Only materials whose ledger holds nothing but opening balances /
-- adjustments / corrections (all typed in the registered unit) are
-- converted; one with receipts or issues is skipped and reported -- count it
-- with a stock count instead. A preform with no bag size is reported too.
-- Lugbe only; Kubwa is not read or changed. Audit-logged; safe to run again
-- (a converted material's unit is Piece, so it is not picked a second time).
-- ============================================================================

DO $$
DECLARE
  v_f uuid := (SELECT id FROM factories WHERE code = 'lugbe');
  m record;
  v_done int := 0;
  v_skipped int := 0;
  v_log jsonb := '[]'::jsonb;
BEGIN
  IF v_f IS NULL THEN
    RAISE EXCEPTION 'Lugbe Factory not found -- nothing changed';
  END IF;

  FOR m IN
    SELECT r.* FROM raw_materials r
     WHERE r.factory_id = v_f
       AND (COALESCE(r.is_preform, false) OR r.name ILIKE '%preform%')
       AND lower(btrim(r.unit)) IN ('bag', 'bags')
     ORDER BY r.name
  LOOP
    IF COALESCE(m.pieces_per_bag, 0) <= 0 THEN
      v_skipped := v_skipped + 1;
      RAISE NOTICE 'SKIPPED  % -- no pieces per bag set; set it on the Store page, then run this again', m.name;
      v_log := v_log || jsonb_build_object('id', m.id, 'name', m.name, 'result', 'skipped: no bag size');
      CONTINUE;
    END IF;
    IF EXISTS (SELECT 1 FROM raw_material_movements
                WHERE material_id = m.id
                  AND movement_type NOT IN ('opening_balance', 'adjusted', 'correction')) THEN
      v_skipped := v_skipped + 1;
      RAISE NOTICE 'SKIPPED  % -- has receipts/issues on its ledger; fix with a stock count', m.name;
      v_log := v_log || jsonb_build_object('id', m.id, 'name', m.name, 'result', 'skipped: has receipts or issues',
                                           'stock', m.current_stock);
      CONTINUE;
    END IF;

    UPDATE raw_material_movements
       SET quantity = quantity * m.pieces_per_bag,
           quantity_before = quantity_before * m.pieces_per_bag,
           quantity_after = quantity_after * m.pieces_per_bag,
           unit_cost = CASE WHEN unit_cost IS NULL THEN NULL ELSE round(unit_cost / m.pieces_per_bag, 2) END
     WHERE material_id = m.id;

    UPDATE raw_materials
       SET opening_stock = COALESCE(opening_stock, 0) * m.pieces_per_bag,
           current_stock = COALESCE(current_stock, 0) * m.pieces_per_bag,
           unit_cost = round(COALESCE(unit_cost, 0) / m.pieces_per_bag, 4),
           current_value = COALESCE(current_value, 0),
           unit = 'Piece',
           updated_at = now()
     WHERE id = m.id;

    v_done := v_done + 1;
    RAISE NOTICE 'CONVERTED % : % bags x % = % pieces', m.name, m.current_stock, m.pieces_per_bag,
      m.current_stock * m.pieces_per_bag;
    v_log := v_log || jsonb_build_object('id', m.id, 'name', m.name, 'bags', m.current_stock,
                                         'pieces_per_bag', m.pieces_per_bag,
                                         'pieces', m.current_stock * m.pieces_per_bag);
  END LOOP;

  INSERT INTO audit_logs (user_id, factory_id, action, entity, entity_id, new_value)
  VALUES (auth.uid(), v_f, 'preform_bags_to_pieces', 'raw_materials', 'LUG-PREFORM-BAGS-2026-12-02',
          jsonb_build_object('converted', v_done, 'skipped', v_skipped, 'lines', v_log));
  RAISE NOTICE 'Lugbe preforms: % converted from bags to pieces, % skipped', v_done, v_skipped;
END $$;
