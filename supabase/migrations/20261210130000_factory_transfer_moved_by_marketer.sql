-- ============================================================================
-- Posting between factories: the marketer who moves the goods
-- ----------------------------------------------------------------------------
-- User (2026-12-10): "in transferring products amongst the factory, add a box
-- where a marketer assigned to move the products can be clicked on a
-- dropdown to select as the person to move the products for both factories".
--
--   * factory_transfers.moved_by_rep_id -- the marketer taking the goods
--     across (optional). Any active marketer of Kubwa or Lugbe.
--   * post_factory_transfer: payload moved_by_rep_id, checked; otherwise as
--     20261204190000 (stock still moves at once, same receivers).
--   * factory_transfers_list: a moved_by column (Transfers tab, both sides).
--   * factory_transfer_movers(factory): the marketers to pick from, both
--     factories, for the Warehouse officer (who may not read the other
--     factory's marketers).
-- Information only: nothing is added to or taken off the marketer's stock or
-- account. Kubwa and Lugbe. Paste into the Supabase SQL Editor.
-- ============================================================================

ALTER TABLE public.factory_transfers
  ADD COLUMN IF NOT EXISTS moved_by_rep_id uuid REFERENCES public.sales_reps(id);

CREATE OR REPLACE FUNCTION public.factory_transfer_movers(p_factory uuid)
RETURNS TABLE(id uuid, name text, factory text)
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public AS $fn$
BEGIN
  IF NOT (public.has_permission(auth.uid(), 'distribution'::module_key, 'create'::action_key)
       OR public.has_permission(auth.uid(), 'finished-goods'::module_key, 'create'::action_key)
       OR public.has_permission(auth.uid(), 'finished-goods'::module_key, 'view'::action_key)) THEN
    RAISE EXCEPTION 'Insufficient permissions';
  END IF;
  RETURN QUERY
  SELECT r.id, r.full_name::text, replace(f.name, ' Factory', '')::text
    FROM sales_reps r JOIN factories f ON f.id = r.factory_id
   WHERE r.kind = 'rep' AND r.status = 'active' AND f.code IN ('water', 'lugbe')
   ORDER BY (r.factory_id = p_factory) DESC, f.name, r.full_name;
END;
$fn$;
REVOKE ALL ON FUNCTION public.factory_transfer_movers(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.factory_transfer_movers(uuid) TO authenticated;

CREATE OR REPLACE FUNCTION public.post_factory_transfer(payload jsonb)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE
  v_uid uuid := auth.uid();
  v_from uuid := (payload->>'factory_id')::uuid;
  v_to uuid := NULLIF(payload->>'to_factory_id', '')::uuid;
  v_date date := COALESCE(NULLIF(payload->>'transfer_date', '')::date, (now() AT TIME ZONE 'Africa/Lagos')::date);
  v_notes text := NULLIF(btrim(COALESCE(payload->>'notes', '')), '');
  v_ref text := NULLIF(btrim(COALESCE(payload->>'client_ref', '')), '');
  v_items jsonb := payload->'items';
  v_item jsonb;
  v_p products%ROWTYPE;
  v_t products%ROWTYPE;
  v_qty numeric;
  v_target uuid;
  v_receiver uuid;
  v_id uuid;
  v_number text;
  v_total numeric := 0;
  v_from_name text;
  v_to_name text;
  v_seen uuid[] := '{}';
  v_lines jsonb := '[]'::jsonb;
  v_existing factory_transfers%ROWTYPE;
  v_mover uuid := NULLIF(payload->>'moved_by_rep_id', '')::uuid;
BEGIN
  IF NOT (public.has_permission(v_uid, 'distribution'::module_key, 'create'::action_key)
       OR public.has_permission(v_uid, 'finished-goods'::module_key, 'create'::action_key)) THEN
    RAISE EXCEPTION 'Insufficient permissions';
  END IF;
  IF v_from IS NULL OR v_to IS NULL THEN RAISE EXCEPTION 'Pick the factory to post to'; END IF;
  IF NOT public._works_in_factory(v_uid, v_from) THEN RAISE EXCEPTION 'Insufficient permissions'; END IF;
  IF (SELECT count(*) FROM factories WHERE id IN (v_from, v_to) AND code IN ('water', 'lugbe')) <> 2 OR v_from = v_to THEN
    RAISE EXCEPTION 'Postings go between Kubwa and Lugbe only';
  END IF;
  IF v_items IS NULL OR jsonb_array_length(v_items) = 0 THEN RAISE EXCEPTION 'Add at least one product and quantity'; END IF;
  IF v_mover IS NOT NULL AND NOT EXISTS (
       SELECT 1 FROM sales_reps r WHERE r.id = v_mover AND r.kind = 'rep' AND r.status = 'active'
          AND r.factory_id IN (v_from, v_to)) THEN
    RAISE EXCEPTION 'Pick an active marketer of Kubwa or Lugbe to move the goods';
  END IF;

  -- A double tap or a retry gets the first posting back.
  IF v_ref IS NOT NULL THEN
    SELECT * INTO v_existing FROM factory_transfers WHERE client_ref = v_ref;
    IF FOUND THEN
      RETURN jsonb_build_object('id', v_existing.id, 'transfer_number', v_existing.transfer_number,
                                'total_value', v_existing.total_value, 'replayed', true);
    END IF;
  END IF;

  v_from_name := (SELECT name FROM factories WHERE id = v_from);
  v_to_name := (SELECT name FROM factories WHERE id = v_to);

  -- Check every line first: all or nothing.
  FOR v_item IN SELECT * FROM jsonb_array_elements(v_items) LOOP
    SELECT * INTO v_p FROM products WHERE id = (v_item->>'product_id')::uuid FOR UPDATE;
    IF NOT FOUND OR v_p.factory_id <> v_from THEN RAISE EXCEPTION 'Product not found in %', v_from_name; END IF;
    IF v_p.product_type <> 'finished' THEN RAISE EXCEPTION '% is not a finished product', v_p.name; END IF;
    IF v_p.id = ANY(v_seen) THEN RAISE EXCEPTION '% is listed twice -- put it on one line', v_p.name; END IF;
    v_seen := v_seen || v_p.id;
    IF NOT public._user_may_handle_product(v_uid, v_p.id) THEN
      RAISE EXCEPTION '% is not one of your products -- it is handled by another Warehouse officer', v_p.name;
    END IF;
    v_qty := (v_item->>'quantity')::numeric;
    IF v_qty IS NULL OR v_qty <= 0 THEN RAISE EXCEPTION 'Enter a quantity for %', v_p.name; END IF;
    IF v_p.current_stock < v_qty THEN
      RAISE EXCEPTION 'Only % % of % in the Warehouse', v_p.current_stock, v_p.unit, v_p.name;
    END IF;
    PERFORM public._transfer_target_product(v_p.id, v_to);
  END LOOP;

  v_number := 'TRF-' || to_char(v_date, 'YYYYMMDD') || '-' || lpad(((floor(random() * 99999))::int)::text, 5, '0');
  INSERT INTO factory_transfers(transfer_number, from_factory_id, to_factory_id, transfer_date, notes, client_ref, created_by,
                                moved_by_rep_id)
  VALUES (v_number, v_from, v_to, v_date, v_notes, v_ref, v_uid, v_mover)
  RETURNING id INTO v_id;

  FOR v_item IN SELECT * FROM jsonb_array_elements(v_items) LOOP
    SELECT * INTO v_p FROM products WHERE id = (v_item->>'product_id')::uuid FOR UPDATE;
    v_qty := (v_item->>'quantity')::numeric;
    v_target := public._transfer_target_product(v_p.id, v_to);
    SELECT * INTO v_t FROM products WHERE id = v_target FOR UPDATE;
    v_receiver := public._transfer_receiver(v_to, v_target);

    INSERT INTO factory_transfer_items(transfer_id, from_product_id, to_product_id, quantity, unit_price, receiver_id)
    VALUES (v_id, v_p.id, v_t.id, v_qty, COALESCE(v_p.unit_price, 0), v_receiver);
    v_total := v_total + v_qty * COALESCE(v_p.unit_price, 0);

    -- Out of the sending Warehouse ...
    UPDATE products SET current_stock = current_stock - v_qty, updated_at = now() WHERE id = v_p.id;
    INSERT INTO inventory_movements(factory_id, product_id, movement_type, quantity, reference, reason, user_id, quantity_before, quantity_after)
    VALUES (v_from, v_p.id, 'transferred', v_qty, v_number, 'Posted to ' || v_to_name, v_uid,
            v_p.current_stock, v_p.current_stock - v_qty);
    -- ... and straight into the receiving one.
    UPDATE products SET current_stock = current_stock + v_qty, updated_at = now() WHERE id = v_t.id;
    INSERT INTO inventory_movements(factory_id, product_id, movement_type, quantity, reference, reason, user_id, quantity_before, quantity_after)
    VALUES (v_to, v_t.id, 'received', v_qty, v_number, 'From ' || v_from_name, v_uid,
            v_t.current_stock, v_t.current_stock + v_qty);

    v_lines := v_lines || jsonb_build_object('product', v_t.name, 'quantity', v_qty, 'receiver', v_receiver);
  END LOOP;

  UPDATE factory_transfers SET total_value = v_total WHERE id = v_id;

  -- Tell whoever it landed with.
  INSERT INTO notifications(user_id, factory_id, title, body)
  SELECT r.receiver_id, v_to, 'Products from ' || v_from_name,
         v_number || ': ' || string_agg(p.name || ' × ' || trim(to_char(r.quantity, 'FM999G999G990D###')), ', ' ORDER BY p.name)
           || ' -- now in your Warehouse stock'
    FROM factory_transfer_items r JOIN products p ON p.id = r.to_product_id
   WHERE r.transfer_id = v_id AND r.receiver_id IS NOT NULL
   GROUP BY r.receiver_id;

  INSERT INTO audit_logs(user_id, factory_id, action, entity, entity_id, new_value)
  VALUES (v_uid, v_from, 'post_factory_transfer', 'factory_transfers', v_id::text,
          jsonb_build_object('transfer_number', v_number, 'to', v_to_name, 'lines', v_lines, 'total_value', v_total));

  RETURN jsonb_build_object('id', v_id, 'transfer_number', v_number, 'total_value', v_total, 'to', v_to_name);
END;
$$;
REVOKE ALL ON FUNCTION public.post_factory_transfer(jsonb) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.post_factory_transfer(jsonb) TO authenticated;

DROP FUNCTION IF EXISTS public.factory_transfers_list(uuid, date, date);
CREATE OR REPLACE FUNCTION public.factory_transfers_list(p_factory uuid, p_from date, p_to date)
RETURNS TABLE(id uuid, transfer_number text, direction text, other_factory text, transfer_date date,
              items text, quantity numeric, total_value numeric, status text, posted_by text,
              received_by text, notes text, created_at timestamptz, moved_by text)
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public AS $$
BEGIN
  IF NOT (public.has_permission(auth.uid(), 'finished-goods'::module_key, 'view'::action_key)
       OR public.has_permission(auth.uid(), 'distribution'::module_key, 'view'::action_key)) THEN
    RAISE EXCEPTION 'Insufficient permissions';
  END IF;
  RETURN QUERY
  SELECT t.id, t.transfer_number,
         CASE WHEN t.from_factory_id = p_factory THEN 'out' ELSE 'in' END,
         (SELECT f.name FROM factories f
           WHERE f.id = CASE WHEN t.from_factory_id = p_factory THEN t.to_factory_id ELSE t.from_factory_id END),
         t.transfer_date,
         (SELECT string_agg(p.name || ' × ' || trim(to_char(i.quantity, 'FM999G999G990D###')), ', ' ORDER BY p.name)
            FROM factory_transfer_items i
            JOIN products p ON p.id = CASE WHEN t.from_factory_id = p_factory THEN i.from_product_id ELSE i.to_product_id END
           WHERE i.transfer_id = t.id),
         (SELECT COALESCE(SUM(i.quantity), 0) FROM factory_transfer_items i WHERE i.transfer_id = t.id),
         t.total_value, t.status,
         (SELECT COALESCE(NULLIF(pf.full_name, ''), pf.email) FROM profiles pf WHERE pf.id = t.created_by),
         (SELECT string_agg(DISTINCT COALESCE(NULLIF(pf.full_name, ''), pf.email), ', ')
            FROM factory_transfer_items i JOIN profiles pf ON pf.id = i.receiver_id WHERE i.transfer_id = t.id),
         t.notes, t.created_at,
         (SELECT r.full_name::text FROM sales_reps r WHERE r.id = t.moved_by_rep_id)
    FROM factory_transfers t
   WHERE (t.from_factory_id = p_factory OR t.to_factory_id = p_factory)
     AND t.transfer_date BETWEEN p_from AND p_to
   ORDER BY t.created_at DESC;
END;
$$;
REVOKE ALL ON FUNCTION public.factory_transfers_list(uuid, date, date) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.factory_transfers_list(uuid, date, date) TO authenticated;

NOTIFY pgrst, 'reload schema';
