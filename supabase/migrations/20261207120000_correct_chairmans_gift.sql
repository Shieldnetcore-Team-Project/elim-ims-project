-- ============================================================================
-- Correct and repost a Chairman's gift (7 Dec 2026)
-- ----------------------------------------------------------------------------
-- User (2026-12-07): a gift posting must be correctable and repostable, the
-- way postings to marketers and office deliveries are. (One was posted as
-- "Home Use" that should read "Christmas gift".)
--   correct_chairmans_gift(id, { recipient, gift_date, notes, reason, items })
--     * who it was given to, the date, the note, the products and quantities;
--       a reason is required and the old record is kept in the audit log
--     * the gift keeps its number and its place in the lists and reads
--       "corrected"; its stock lines are put right where they stand, so the
--       day's Gift column shows the right figures and nothing looks like new
--       stock in or a second gift
--     * Warehouse stock moves only by the difference; products already on the
--       gift keep the price they were posted at
--     * an officer can only change the products they handle
-- Same right as posting a gift (distribution create). Both factories.
-- No record is changed by running this. Safe to run again.
-- ============================================================================

ALTER TABLE public.chairmans_gifts DROP CONSTRAINT IF EXISTS chairmans_gifts_status_check;
ALTER TABLE public.chairmans_gifts ADD CONSTRAINT chairmans_gifts_status_check CHECK (status IN ('posted', 'corrected'));

CREATE OR REPLACE FUNCTION public.correct_chairmans_gift(p_id uuid, payload jsonb)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE
  v_uid uuid := auth.uid();
  v_g chairmans_gifts%ROWTYPE;
  v_reason text := NULLIF(btrim(COALESCE(payload->>'reason', '')), '');
  v_recipient text := NULLIF(btrim(COALESCE(payload->>'recipient', '')), '');
  v_notes text := NULLIF(btrim(COALESCE(payload->>'notes', '')), '');
  v_date date;
  v_old jsonb;
  v_new jsonb;
  v_label text;
  v_p products%ROWTYPE;
  v_keep uuid;
  v_less numeric;
  x record;
BEGIN
  IF NOT public.has_permission(v_uid, 'distribution'::module_key, 'create'::action_key) THEN
    RAISE EXCEPTION 'Insufficient permissions';
  END IF;
  SELECT * INTO v_g FROM chairmans_gifts WHERE id = p_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Gift not found'; END IF;
  IF NOT public._works_in_factory(v_uid, v_g.factory_id) THEN RAISE EXCEPTION 'Insufficient permissions'; END IF;
  IF v_reason IS NULL THEN RAISE EXCEPTION 'Enter the reason for the correction'; END IF;
  v_date := COALESCE(NULLIF(payload->>'gift_date', '')::date, v_g.gift_date);
  IF v_date > (now() AT TIME ZONE 'Africa/Lagos')::date THEN RAISE EXCEPTION 'The date cannot be in the future'; END IF;
  IF jsonb_typeof(payload->'items') IS DISTINCT FROM 'array' OR jsonb_array_length(payload->'items') = 0 THEN
    RAISE EXCEPTION 'Add at least one product';
  END IF;
  IF EXISTS (SELECT 1 FROM jsonb_array_elements(payload->'items') e
              WHERE COALESCE((e->>'quantity')::numeric, 0) <= 0 OR NULLIF(e->>'product_id', '') IS NULL) THEN
    RAISE EXCEPTION 'Quantity must be > 0';
  END IF;

  v_label := 'Chairman''s gift' || COALESCE(' to ' || v_recipient, '');
  SELECT jsonb_agg(jsonb_build_object('product', p.name, 'quantity', i.quantity) ORDER BY p.name) INTO v_old
    FROM chairmans_gift_items i JOIN products p ON p.id = i.product_id WHERE i.gift_id = p_id;

  -- Each product whose quantity changes (one line per product), in id order.
  FOR x IN
    SELECT COALESCE(o.pid, n.pid) AS pid, COALESCE(o.q, 0) AS old_q, COALESCE(n.q, 0) AS new_q
      FROM (SELECT product_id AS pid, SUM(quantity) AS q FROM chairmans_gift_items WHERE gift_id = p_id GROUP BY 1) o
      FULL JOIN (SELECT (e->>'product_id')::uuid AS pid, SUM((e->>'quantity')::numeric) AS q
                   FROM jsonb_array_elements(payload->'items') e GROUP BY 1) n ON n.pid = o.pid
     WHERE COALESCE(o.q, 0) <> COALESCE(n.q, 0)
     ORDER BY 1
  LOOP
    SELECT * INTO v_p FROM products WHERE id = x.pid AND factory_id = v_g.factory_id FOR UPDATE;
    IF NOT FOUND THEN RAISE EXCEPTION 'Product does not belong to factory'; END IF;
    IF NOT public._user_may_handle_product(v_uid, x.pid) THEN
      RAISE EXCEPTION '% is not one of your products -- it is handled by another Warehouse officer', v_p.name;
    END IF;
    v_less := x.old_q - x.new_q;  -- back into the Warehouse (minus = more taken out)
    IF v_p.current_stock + v_less < 0 THEN
      RAISE EXCEPTION 'Insufficient warehouse stock for %: have %, need % more',
        v_p.name, trim_scale(v_p.current_stock), trim_scale(-v_less);
    END IF;
    UPDATE products SET current_stock = current_stock + v_less, updated_at = now() WHERE id = x.pid;

    -- Later lines' running stock first, then the gift's own line.
    UPDATE inventory_movements
       SET quantity_before = quantity_before + v_less, quantity_after = quantity_after + v_less
     WHERE product_id = x.pid AND created_at > v_g.created_at AND reference IS DISTINCT FROM v_g.gift_number;

    v_keep := (SELECT m.id FROM inventory_movements m
                WHERE m.factory_id = v_g.factory_id AND m.product_id = x.pid AND m.reference = v_g.gift_number
                ORDER BY m.quantity_before DESC NULLS LAST LIMIT 1);
    DELETE FROM inventory_movements m
     WHERE m.factory_id = v_g.factory_id AND m.product_id = x.pid AND m.reference = v_g.gift_number
       AND (x.new_q = 0 OR m.id <> v_keep);
    IF x.new_q > 0 AND v_keep IS NOT NULL THEN
      UPDATE inventory_movements SET quantity = x.new_q, quantity_after = quantity_before - x.new_q WHERE id = v_keep;
    ELSIF x.new_q > 0 THEN
      -- A product added to the gift: on the gift's own day, at the stock it had then.
      INSERT INTO inventory_movements(factory_id, product_id, movement_type, quantity, reference, reason, user_id,
                                      quantity_before, quantity_after, created_at)
      SELECT v_g.factory_id, x.pid, 'issued', x.new_q, v_g.gift_number, v_label, v_uid,
             s.q, s.q - x.new_q, v_g.created_at
        FROM (SELECT v_p.current_stock - COALESCE(SUM(COALESCE(m.quantity_after - m.quantity_before,
                       CASE WHEN m.movement_type::text IN ('sold', 'issued', 'transferred', 'damaged', 'used_for_production')
                            THEN -abs(m.quantity) ELSE m.quantity END)), 0) AS q
                FROM inventory_movements m WHERE m.product_id = x.pid AND m.created_at > v_g.created_at) s;
    END IF;
  END LOOP;

  UPDATE inventory_movements SET reason = v_label WHERE factory_id = v_g.factory_id AND reference = v_g.gift_number;

  -- The gift's lines: the price each product was posted at, or today's for a new one.
  WITH was AS (
    DELETE FROM chairmans_gift_items WHERE gift_id = p_id RETURNING product_id, unit_cost
  )
  INSERT INTO chairmans_gift_items(gift_id, product_id, quantity, unit_cost, line_value)
  SELECT p_id, n.pid, n.q, c.cost, n.q * c.cost
    FROM (SELECT (e->>'product_id')::uuid AS pid, SUM((e->>'quantity')::numeric) AS q
            FROM jsonb_array_elements(payload->'items') e GROUP BY 1) n
    JOIN products p ON p.id = n.pid
   CROSS JOIN LATERAL (SELECT COALESCE((SELECT MAX(w.unit_cost) FROM was w WHERE w.product_id = n.pid),
                                       p.unit_price, 0) AS cost) c;

  UPDATE chairmans_gifts
     SET recipient = v_recipient, notes = v_notes, gift_date = v_date, status = 'corrected',
         total_value = (SELECT COALESCE(SUM(line_value), 0) FROM chairmans_gift_items WHERE gift_id = p_id)
   WHERE id = p_id;

  SELECT jsonb_agg(jsonb_build_object('product', p.name, 'quantity', i.quantity) ORDER BY p.name) INTO v_new
    FROM chairmans_gift_items i JOIN products p ON p.id = i.product_id WHERE i.gift_id = p_id;
  INSERT INTO audit_logs(user_id, factory_id, action, entity, entity_id, old_value, new_value)
  VALUES (v_uid, v_g.factory_id, 'correct_chairmans_gift', 'chairmans_gift', p_id::text,
          jsonb_build_object('gift_number', v_g.gift_number, 'recipient', v_g.recipient, 'gift_date', v_g.gift_date,
                             'notes', v_g.notes, 'total_value', v_g.total_value, 'items', v_old),
          jsonb_build_object('recipient', v_recipient, 'gift_date', v_date, 'notes', v_notes, 'items', v_new,
                             'reason', v_reason));
  RETURN jsonb_build_object('id', p_id, 'gift_number', v_g.gift_number);
END;
$$;
REVOKE ALL ON FUNCTION public.correct_chairmans_gift(uuid, jsonb) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.correct_chairmans_gift(uuid, jsonb) TO authenticated;

NOTIFY pgrst, 'reload schema';
