-- ============================================================================
-- 1. Lugbe Store: four materials' opening stock and units replaced
-- ----------------------------------------------------------------------------
-- User (2026-12-03): "input these items and replace the opening stock, change
-- the units to what is here":
--   AUTOMATIC LABEL-50CL        45      Roll    (was 50 Carton, then -5 adjusted)
--   JUG TAMPER PROOF            17,200  Piece   (was 19,200, then -2,000 adjusted)
--   JUG PREFORM                 16      cartons, kept in PIECES (user, 3 Dec:
--                                       "JUG PREFORM in Stella's system is pieces")
--                                       = 16 x 26 pcs per carton = 416 Piece
--   PREFORM 14.8GM [SENTRIC]    13      Bag     (in pieces if it has a bag size,
--                                                 as every Lugbe preform is kept)
-- For each material (Lugbe only, matched by name ignoring case/punctuation):
--   * its "Opening balance" ledger row is set to the new figure (one is added
--     on 1 Dec 2026 if it has none);
--   * the adjustments / corrections typed to reach that figure are removed,
--     so the figure is not taken off twice;
--   * the unit is set as above;
--   * current stock moves by exactly the change made, so any receipts and
--     issues since stay counted.
-- Kubwa is not read or changed. Audit-logged; safe to run again (the second
-- run finds the figures already in place and changes nothing).
-- ============================================================================

DO $$
DECLARE
  v_f uuid := (SELECT id FROM factories WHERE code = 'lugbe');
  v_at constant timestamptz := '2026-12-01 07:00:00+01';
  v_ref constant text := 'LUG-OPENING-2026-12-01';
  l record;
  m raw_materials%ROWTYPE;
  v_n int;
  v_target numeric;
  v_unit text;
  v_per numeric;
  v_cost_div numeric;
  v_old_open numeric;
  v_adj numeric;
  v_open_id uuid;
  v_delta numeric;
  v_log jsonb := '[]'::jsonb;
BEGIN
  IF v_f IS NULL THEN
    RAISE EXCEPTION 'Lugbe Factory not found -- nothing changed';
  END IF;

  FOR l IN
    SELECT * FROM (VALUES
      (1, 'AUTOMATIC LABEL-50CL',          45::numeric, 'Roll',   false, NULL::numeric),
      (2, 'JUG TAMPER PROOF',              17200,       'Piece',  false, NULL),
      (3, 'JUG PREFORM',                   16,          'Carton', true,  26),
      (4, 'PREFORM 14.8GM [SENTRIC 30MM]', 13,          'Bag',    true,  NULL)
    ) AS t(ord, name, qty, unit, in_bags, def_per)
    ORDER BY ord
  LOOP
    v_n := (SELECT count(*) FROM raw_materials r
             WHERE r.factory_id = v_f
               AND lower(regexp_replace(r.name, '[^a-zA-Z0-9]', '', 'g'))
                 = lower(regexp_replace(l.name, '[^a-zA-Z0-9]', '', 'g')));
    IF v_n <> 1 THEN
      RAISE NOTICE 'SKIPPED  % -- Lugbe has % materials with this name; fix it on the Store page', l.name, v_n;
      v_log := v_log || jsonb_build_object('name', l.name, 'result', format('skipped: %s matches', v_n));
      CONTINUE;
    END IF;
    SELECT * INTO m FROM raw_materials r
     WHERE r.factory_id = v_f
       AND lower(regexp_replace(r.name, '[^a-zA-Z0-9]', '', 'g'))
         = lower(regexp_replace(l.name, '[^a-zA-Z0-9]', '', 'g'));

    -- Packs of a preform with a pack size are kept in pieces (20261202110000);
    -- the Jug Preform falls back to the sheet's 26 pcs per carton. A unit
    -- cost per pack becomes per piece, so the stock value holds.
    v_per := COALESCE(NULLIF(m.pieces_per_bag, 0), l.def_per);
    v_cost_div := 1;
    IF l.in_bags AND COALESCE(v_per, 0) > 0 THEN
      v_target := l.qty * v_per;
      v_unit := 'Piece';
      IF lower(btrim(COALESCE(m.unit, ''))) NOT IN ('piece', 'pieces', 'pcs') THEN
        v_cost_div := v_per;
      END IF;
    ELSE
      v_per := m.pieces_per_bag;
      v_target := l.qty;
      v_unit := l.unit;
    END IF;

    v_open_id := (SELECT id FROM raw_material_movements
                   WHERE material_id = m.id AND movement_type = 'opening_balance'
                   ORDER BY created_at LIMIT 1);
    v_old_open := COALESCE((SELECT sum(quantity) FROM raw_material_movements
                             WHERE material_id = m.id AND movement_type = 'opening_balance'), 0);
    -- What the adjustments did to stock (after - before), whatever their sign.
    v_adj := COALESCE((SELECT sum(COALESCE(quantity_after - quantity_before, quantity))
                         FROM raw_material_movements
                        WHERE material_id = m.id AND movement_type IN ('adjusted', 'correction')), 0);

    DELETE FROM raw_material_movements
     WHERE material_id = m.id AND movement_type IN ('adjusted', 'correction');
    DELETE FROM raw_material_movements
     WHERE material_id = m.id AND movement_type = 'opening_balance' AND id IS DISTINCT FROM v_open_id;

    IF v_open_id IS NULL THEN
      INSERT INTO raw_material_movements (factory_id, material_id, movement_type, quantity, unit_cost, reference,
                                          reason, user_id, quantity_before, quantity_after, created_at)
      VALUES (v_f, m.id, 'opening_balance', v_target, round(COALESCE(m.unit_cost, 0) / v_cost_div, 4), v_ref,
              'Opening stock (Lugbe Store, replaced 3 Dec 2026)', auth.uid(), 0, v_target, v_at);
    ELSE
      UPDATE raw_material_movements
         SET quantity = v_target, quantity_before = 0, quantity_after = v_target,
             unit_cost = CASE WHEN unit_cost IS NULL THEN NULL ELSE round(unit_cost / v_cost_div, 4) END,
             reason = 'Opening stock (Lugbe Store, replaced 3 Dec 2026)'
       WHERE id = v_open_id;
    END IF;

    v_delta := v_target - v_old_open - v_adj;
    UPDATE raw_materials
       SET opening_stock = v_target,
           current_stock = COALESCE(current_stock, 0) + v_delta,
           unit_cost = round(COALESCE(unit_cost, 0) / v_cost_div, 4),
           current_value = (COALESCE(current_stock, 0) + v_delta) * round(COALESCE(unit_cost, 0) / v_cost_div, 4),
           unit = v_unit,
           pieces_per_bag = v_per,
           updated_at = now()
     WHERE id = m.id;

    RAISE NOTICE 'SET      % : opening % % (was %, adjustments % removed), stock % -> %',
      m.name, v_target, v_unit, v_old_open, v_adj, m.current_stock, COALESCE(m.current_stock, 0) + v_delta;
    v_log := v_log || jsonb_build_object('id', m.id, 'name', m.name, 'unit_was', m.unit, 'unit', v_unit,
                                         'opening_was', v_old_open, 'adjustments_removed', v_adj,
                                         'opening', v_target, 'stock_was', m.current_stock,
                                         'stock', COALESCE(m.current_stock, 0) + v_delta);
  END LOOP;

  INSERT INTO audit_logs (user_id, factory_id, action, entity, entity_id, new_value)
  VALUES (auth.uid(), v_f, 'opening_stock_replaced', 'raw_materials', 'LUG-OPENING-FIX-2026-12-03',
          jsonb_build_object('source', 'User list, 3 Dec 2026', 'lines', v_log));
END $$;

-- ============================================================================
-- 1b. Lugbe Store: what is recorded as received so far = opening stock
-- ----------------------------------------------------------------------------
-- User (2026-12-03): "the qty in should be the opening stock ... for the
-- record in the system now, let it be opening stocks". Every Lugbe Store
-- receipt already on the ledger becomes an "Opening balance" row (same
-- quantity, same day, stock unchanged). The Store report now shows opening
-- balances under Opening, so these leave Qty In; receipts and returns the
-- Store records from now on stay Qty In. Lugbe only; safe to run again.
-- ============================================================================

DO $$
DECLARE
  v_f uuid := (SELECT id FROM factories WHERE code = 'lugbe');
  v_n int;
  v_log jsonb;
BEGIN
  IF v_f IS NULL THEN
    RAISE EXCEPTION 'Lugbe Factory not found -- nothing changed';
  END IF;
  SELECT COALESCE(jsonb_agg(jsonb_build_object('id', mv.id, 'material', r.name, 'quantity', mv.quantity,
                                               'date', mv.created_at, 'reference', mv.reference)), '[]'::jsonb)
    INTO v_log
    FROM raw_material_movements mv JOIN raw_materials r ON r.id = mv.material_id
   WHERE mv.factory_id = v_f AND mv.movement_type = 'received' AND mv.created_at < now();

  UPDATE raw_material_movements
     SET movement_type = 'opening_balance',
         reason = COALESCE(NULLIF(reason, '') || ' -- ', '') || 'counted as opening stock (3 Dec 2026)'
   WHERE factory_id = v_f AND movement_type = 'received' AND created_at < now();
  GET DIAGNOSTICS v_n = ROW_COUNT;

  INSERT INTO audit_logs (user_id, factory_id, action, entity, entity_id, new_value)
  VALUES (auth.uid(), v_f, 'receipts_to_opening', 'raw_material_movements', 'LUG-RECEIPTS-TO-OPENING-2026-12-03',
          jsonb_build_object('rows', v_n, 'lines', v_log));
  RAISE NOTICE 'Lugbe Store: % receipts now counted as opening stock', v_n;
END $$;

-- ============================================================================
-- 2. Retail POS: the shop's recent sales for the Retail Shop staff
-- ----------------------------------------------------------------------------
-- User (2026-12-03): in Kubwa, Retail -> POS shows "No sales yet" for the
-- shop (Dorcas). The list read the sales table directly, so the shop staff
-- only saw it if their account passed the table's read rule. This returns
-- the factory's Retail Shop (outlet) sales to anyone with the Sales page
-- (view or read) or Finance view -- the same people who may open Retail.
-- ============================================================================

CREATE OR REPLACE FUNCTION public.retail_pos_sales(p_factory uuid, p_limit int DEFAULT 200)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public AS $$
DECLARE
  v_uid uuid := auth.uid();
BEGIN
  IF NOT (public.has_permission(v_uid, 'sales'::module_key, 'view'::action_key)
       OR public.has_permission(v_uid, 'sales'::module_key, 'write'::action_key)
       OR public.has_permission(v_uid, 'finance'::module_key, 'view'::action_key)) THEN
    RAISE EXCEPTION 'Insufficient permissions';
  END IF;
  RETURN COALESCE((
    SELECT jsonb_agg(row ORDER BY (row->>'created_at')::timestamptz DESC)
      FROM (
        SELECT jsonb_build_object(
                 'id', s.id, 'invoice_number', s.invoice_number, 'sale_date', s.sale_date,
                 'customer_id', s.customer_id, 'customer_name', s.customer_name,
                 'grand_total', s.grand_total, 'amount_paid', s.amount_paid, 'balance', s.balance,
                 'credit_applied', s.credit_applied, 'payment_method', s.payment_method,
                 'created_at', s.created_at, 'is_pr', s.is_pr, 'status', s.status,
                 'created_by', s.created_by, 'rejected_reason', s.rejected_reason,
                 'sales_person', s.sales_person, 'is_warehouse_posting', s.is_warehouse_posting,
                 'sale_items', COALESCE((
                   SELECT jsonb_agg(jsonb_build_object(
                            'quantity', si.quantity, 'jar_mode', si.jar_mode,
                            'products', CASE WHEN p.id IS NULL THEN NULL
                                             ELSE jsonb_build_object('name', p.name, 'unit', p.unit) END))
                     FROM sale_items si LEFT JOIN products p ON p.id = si.product_id
                    WHERE si.sale_id = s.id), '[]'::jsonb)) AS row
          FROM sales s
         WHERE s.factory_id = p_factory
           AND s.deleted_at IS NULL
           AND s.sales_rep_id IN (SELECT r.id FROM sales_reps r
                                   WHERE r.factory_id = p_factory AND r.kind = 'outlet')
         ORDER BY s.created_at DESC
         LIMIT LEAST(GREATEST(COALESCE(p_limit, 200), 1), 500)
      ) x), '[]'::jsonb);
END;
$$;
REVOKE ALL ON FUNCTION public.retail_pos_sales(uuid, int) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.retail_pos_sales(uuid, int) TO authenticated;
