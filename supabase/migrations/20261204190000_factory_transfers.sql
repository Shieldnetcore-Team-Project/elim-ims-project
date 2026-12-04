-- ============================================================================
-- Warehouse posting between factories: Kubwa <-> Lugbe
-- ----------------------------------------------------------------------------
-- User (2026-12-04): "create posting from lugbe to kubwa and from kubwa to
-- lugbe, add it in the warehouse so that warehouse from each factories can
-- post products to each other, it goes directly to the warehouses and to
-- Kubwa, all bottles goes to kemi while all sachets and dispensers goes to
-- gideon then all products from kubwa goes to prudence warehouse from kubwa".
--
-- Warehouse › Post › Kubwa Factory / Lugbe Factory (post_factory_transfer):
--   * the poster picks products from their own Warehouse stock (only the
--     products they handle -- _user_may_handle_product) and quantities;
--   * all at once, no acceptance step: the stock leaves the sending
--     Warehouse ('transferred' movement) and lands in the receiving
--     Warehouse ('received' movement), both on the transfer number TRF-...;
--   * each product goes to the receiving factory's product of the same name
--     (case, spaces, punctuation, "Bottled"/"Bottle", "Satchet"/"Sachet",
--     "Ltr"/"Litre"/"L" ignored). A product the other factory doesn't have
--     is refused with its name -- nothing is posted;
--   * who it lands with (factory_transfer_receivers): in Kubwa, bottles ->
--     Kemi, sachet and dispensers (and jugs) -> Gideon; in Lugbe, everything
--     -> Prudence. Each gets a notification; the receiver is kept on the
--     line. Their product isolation already shows them only their products.
--   * valued at the sending product's selling price (for reference only --
--     nothing is billed, it is not a sale).
-- cancel_factory_transfer: the sending Warehouse undoes a wrong posting --
--   the goods go back, while the receiving Warehouse still has them.
-- factory_transfers_list: this factory's transfers out and in (the dialog).
-- warehouse_activity: transfers show on the Activity Log of both factories.
-- Kubwa and Lugbe only (Jos keeps its own stock). Audit-logged.
-- ============================================================================

-- ---------------------------------------------------------------- tables
CREATE TABLE IF NOT EXISTS public.factory_transfers (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  transfer_number text NOT NULL UNIQUE,
  from_factory_id uuid NOT NULL REFERENCES public.factories(id),
  to_factory_id uuid NOT NULL REFERENCES public.factories(id),
  transfer_date date NOT NULL DEFAULT CURRENT_DATE,
  notes text,
  status text NOT NULL DEFAULT 'posted' CHECK (status IN ('posted', 'cancelled')),
  total_value numeric(14,2) NOT NULL DEFAULT 0,
  client_ref text UNIQUE,
  created_by uuid REFERENCES auth.users(id),
  created_at timestamptz NOT NULL DEFAULT now(),
  cancelled_by uuid REFERENCES auth.users(id),
  cancelled_at timestamptz,
  cancel_reason text,
  CHECK (from_factory_id <> to_factory_id)
);
CREATE INDEX IF NOT EXISTS idx_factory_transfers_from ON public.factory_transfers (from_factory_id, transfer_date);
CREATE INDEX IF NOT EXISTS idx_factory_transfers_to ON public.factory_transfers (to_factory_id, transfer_date);

CREATE TABLE IF NOT EXISTS public.factory_transfer_items (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  transfer_id uuid NOT NULL REFERENCES public.factory_transfers(id) ON DELETE CASCADE,
  from_product_id uuid NOT NULL REFERENCES public.products(id),
  to_product_id uuid NOT NULL REFERENCES public.products(id),
  quantity numeric NOT NULL CHECK (quantity > 0),
  unit_price numeric(14,2) NOT NULL DEFAULT 0,
  receiver_id uuid REFERENCES auth.users(id)
);
CREATE INDEX IF NOT EXISTS idx_factory_transfer_items_transfer ON public.factory_transfer_items (transfer_id);

-- Who a product lands with in a factory (pattern on the product name; the
-- first match wins, by position).
CREATE TABLE IF NOT EXISTS public.factory_transfer_receivers (
  factory_id uuid NOT NULL REFERENCES public.factories(id) ON DELETE CASCADE,
  user_id uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  name_pattern text NOT NULL,
  label text,
  position int NOT NULL DEFAULT 1,
  PRIMARY KEY (factory_id, user_id, name_pattern)
);

ALTER TABLE public.factory_transfers ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.factory_transfer_items ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.factory_transfer_receivers ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.factory_transfers, public.factory_transfer_items, public.factory_transfer_receivers FROM anon, authenticated;
GRANT ALL ON public.factory_transfers, public.factory_transfer_items, public.factory_transfer_receivers TO service_role;

-- ---------------------------------------------------------------- helpers
-- A product name as compared between factories.
CREATE OR REPLACE FUNCTION public._transfer_product_key(p_name text)
RETURNS text LANGUAGE sql IMMUTABLE AS $$
  SELECT regexp_replace(
           regexp_replace(
             regexp_replace(
               regexp_replace(lower(COALESCE(p_name, '')), 'bottled', 'bottle', 'g'),
             'satchet', 'sachet', 'g'),
           '(litres?|liters?|ltrs?)', 'l', 'g'),
         '[^a-z0-9]', '', 'g');
$$;

-- The receiving factory's product for a product being sent.
CREATE OR REPLACE FUNCTION public._transfer_target_product(p_product uuid, p_to_factory uuid)
RETURNS uuid LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public AS $$
DECLARE
  v_name text := (SELECT name FROM products WHERE id = p_product);
  v_ids uuid[];
BEGIN
  SELECT array_agg(id ORDER BY active DESC, created_at) INTO v_ids FROM products
   WHERE factory_id = p_to_factory AND product_type = 'finished'
     AND public._transfer_product_key(name) = public._transfer_product_key(v_name);
  IF v_ids IS NULL THEN
    RAISE EXCEPTION '% has no product named "%" -- add it there first, then post again',
      (SELECT name FROM factories WHERE id = p_to_factory), v_name;
  END IF;
  -- Several of the same name: the active one, else the oldest.
  RETURN v_ids[1];
END;
$$;
REVOKE ALL ON FUNCTION public._transfer_target_product(uuid, uuid) FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION public._transfer_receiver(p_factory uuid, p_product uuid)
RETURNS uuid LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public AS $$
  SELECT r.user_id FROM factory_transfer_receivers r JOIN products p ON p.id = p_product
   WHERE r.factory_id = p_factory AND p.name ~* r.name_pattern
   ORDER BY r.position, r.name_pattern LIMIT 1;
$$;
REVOKE ALL ON FUNCTION public._transfer_receiver(uuid, uuid) FROM PUBLIC, anon, authenticated;

-- ---------------------------------------------------------------- post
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
  INSERT INTO factory_transfers(transfer_number, from_factory_id, to_factory_id, transfer_date, notes, client_ref, created_by)
  VALUES (v_number, v_from, v_to, v_date, v_notes, v_ref, v_uid)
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

-- ---------------------------------------------------------------- cancel
CREATE OR REPLACE FUNCTION public.cancel_factory_transfer(p_id uuid, p_reason text DEFAULT NULL)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE
  v_uid uuid := auth.uid();
  v_tr factory_transfers%ROWTYPE;
  v_i record;
  v_p products%ROWTYPE;
  v_t products%ROWTYPE;
  v_reason text := COALESCE(NULLIF(btrim(COALESCE(p_reason, '')), ''), 'posted by mistake');
BEGIN
  IF NOT (public.has_permission(v_uid, 'distribution'::module_key, 'create'::action_key)
       OR public.has_permission(v_uid, 'finished-goods'::module_key, 'create'::action_key)) THEN
    RAISE EXCEPTION 'Insufficient permissions';
  END IF;
  SELECT * INTO v_tr FROM factory_transfers WHERE id = p_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Posting not found'; END IF;
  IF NOT public._works_in_factory(v_uid, v_tr.from_factory_id) THEN
    RAISE EXCEPTION 'Only the Warehouse that posted it can cancel it';
  END IF;
  IF v_tr.status <> 'posted' THEN RAISE EXCEPTION '% is already cancelled', v_tr.transfer_number; END IF;

  FOR v_i IN SELECT * FROM factory_transfer_items WHERE transfer_id = p_id LOOP
    IF NOT public._user_may_handle_product(v_uid, v_i.from_product_id) THEN
      RAISE EXCEPTION 'It has products another Warehouse officer handles -- they cancel it';
    END IF;
    SELECT * INTO v_t FROM products WHERE id = v_i.to_product_id FOR UPDATE;
    IF v_t.current_stock < v_i.quantity THEN
      RAISE EXCEPTION '% has only % % of % left -- it can''t all come back', (SELECT name FROM factories WHERE id = v_tr.to_factory_id),
        v_t.current_stock, v_t.unit, v_t.name;
    END IF;
  END LOOP;

  FOR v_i IN SELECT * FROM factory_transfer_items WHERE transfer_id = p_id LOOP
    SELECT * INTO v_t FROM products WHERE id = v_i.to_product_id FOR UPDATE;
    UPDATE products SET current_stock = current_stock - v_i.quantity, updated_at = now() WHERE id = v_t.id;
    INSERT INTO inventory_movements(factory_id, product_id, movement_type, quantity, reference, reason, user_id, quantity_before, quantity_after)
    VALUES (v_tr.to_factory_id, v_t.id, 'correction', -v_i.quantity, v_tr.transfer_number, 'Cancelled: ' || v_reason, v_uid,
            v_t.current_stock, v_t.current_stock - v_i.quantity);
    SELECT * INTO v_p FROM products WHERE id = v_i.from_product_id FOR UPDATE;
    UPDATE products SET current_stock = current_stock + v_i.quantity, updated_at = now() WHERE id = v_p.id;
    INSERT INTO inventory_movements(factory_id, product_id, movement_type, quantity, reference, reason, user_id, quantity_before, quantity_after)
    VALUES (v_tr.from_factory_id, v_p.id, 'returned', v_i.quantity, v_tr.transfer_number, 'Cancelled: ' || v_reason, v_uid,
            v_p.current_stock, v_p.current_stock + v_i.quantity);
  END LOOP;

  UPDATE factory_transfers SET status = 'cancelled', cancelled_by = v_uid, cancelled_at = now(), cancel_reason = v_reason
   WHERE id = p_id;
  INSERT INTO notifications(user_id, factory_id, title, body)
  SELECT DISTINCT receiver_id, v_tr.to_factory_id, 'Posting cancelled',
         v_tr.transfer_number || ' was cancelled by the sending Warehouse; its products left your stock'
    FROM factory_transfer_items WHERE transfer_id = p_id AND receiver_id IS NOT NULL;
  INSERT INTO audit_logs(user_id, factory_id, action, entity, entity_id, new_value)
  VALUES (v_uid, v_tr.from_factory_id, 'cancel_factory_transfer', 'factory_transfers', p_id::text,
          jsonb_build_object('transfer_number', v_tr.transfer_number, 'reason', v_reason));
  RETURN jsonb_build_object('id', p_id, 'transfer_number', v_tr.transfer_number, 'status', 'cancelled');
END;
$$;
REVOKE ALL ON FUNCTION public.cancel_factory_transfer(uuid, text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.cancel_factory_transfer(uuid, text) TO authenticated;

-- ---------------------------------------------------------------- list
CREATE OR REPLACE FUNCTION public.factory_transfers_list(p_factory uuid, p_from date, p_to date)
RETURNS TABLE(id uuid, transfer_number text, direction text, other_factory text, transfer_date date,
              items text, quantity numeric, total_value numeric, status text, posted_by text,
              received_by text, notes text, created_at timestamptz)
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
         t.notes, t.created_at
    FROM factory_transfers t
   WHERE (t.from_factory_id = p_factory OR t.to_factory_id = p_factory)
     AND t.transfer_date BETWEEN p_from AND p_to
   ORDER BY t.created_at DESC;
END;
$$;
REVOKE ALL ON FUNCTION public.factory_transfers_list(uuid, date, date) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.factory_transfers_list(uuid, date, date) TO authenticated;

-- The other factory a Warehouse posts to (Kubwa <-> Lugbe), for the screen.
CREATE OR REPLACE FUNCTION public.factory_transfer_partner(p_factory uuid)
RETURNS TABLE(id uuid, code text, name text)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public AS $$
  SELECT f.id, f.code, f.name FROM factories f
   WHERE f.code IN ('water', 'lugbe') AND f.id <> p_factory
     AND EXISTS (SELECT 1 FROM factories x WHERE x.id = p_factory AND x.code IN ('water', 'lugbe'));
$$;
REVOKE ALL ON FUNCTION public.factory_transfer_partner(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.factory_transfer_partner(uuid) TO authenticated;

-- ---------------------------------------------------------------- receivers
DO $$
DECLARE
  v_r record;
  v_user uuid;
  v_f uuid;
  v_n int;
BEGIN
  FOR v_r IN SELECT * FROM (VALUES
      ('water', 'arogundadeoluwakemi613@gmail.com', 'Kemi', 'bottle', 'Bottles', 1),
      ('water', 'gideonsunday24@gmail.com', 'Gideon', 'sachet|satchet|dispenser|jug', 'Sachet, dispensers and jugs', 2),
      ('lugbe', 'chinoyeprudencia@gmail.com', 'Prudence', '.', 'Every product', 1)
    ) AS t(code, email, who, pattern, label, pos)
  LOOP
    v_f := (SELECT id FROM factories WHERE code = v_r.code);
    v_n := (SELECT count(*) FROM profiles WHERE lower(btrim(email)) = v_r.email);
    IF v_f IS NULL OR v_n <> 1 THEN
      RAISE NOTICE '%: % accounts have % -- not set as a receiver', v_r.who, v_n, v_r.email;
      CONTINUE;
    END IF;
    v_user := (SELECT id FROM profiles WHERE lower(btrim(email)) = v_r.email);
    INSERT INTO factory_transfer_receivers(factory_id, user_id, name_pattern, label, position)
    VALUES (v_f, v_user, v_r.pattern, v_r.label, v_r.pos)
    ON CONFLICT (factory_id, user_id, name_pattern) DO UPDATE SET label = EXCLUDED.label, position = EXCLUDED.position;
  END LOOP;
END $$;


-- ---------------------------------------------------------------- activity log
-- As 20261119090000, plus the postings between factories.
CREATE OR REPLACE FUNCTION public.warehouse_activity(p_factory uuid, p_from date, p_to date)
RETURNS TABLE(kind text, reference text, at timestamptz, party text, items text,
              quantity numeric, status text, posted_by text)
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public AS $fn$
BEGIN
  IF NOT (public.has_permission(auth.uid(), 'finished-goods'::module_key, 'view'::action_key)
       OR public.has_permission(auth.uid(), 'distribution'::module_key, 'view'::action_key)) THEN
    RAISE EXCEPTION 'Insufficient permissions';
  END IF;
  IF p_from IS NULL OR p_to IS NULL OR p_from > p_to THEN
    RAISE EXCEPTION 'Pick a from and to date';
  END IF;

  RETURN QUERY
  SELECT a.* FROM (
    SELECT CASE WHEN r.status = 'rejected' THEN 'refused' ELSE 'received' END,
           r.release_number,
           COALESCE(r.accepted_at, r.released_at),
           'Production'::text,
           pr.name || ' × ' || trim(to_char(COALESCE(r.accepted_quantity, r.quantity), 'FM999G999G990D###')),
           COALESCE(r.accepted_quantity, r.quantity),
           r.status::text,
           (SELECT COALESCE(NULLIF(pf.full_name, ''), pf.email) FROM profiles pf WHERE pf.id = r.accepted_by)
      FROM production_releases r
      JOIN products pr ON pr.id = r.product_id
     WHERE r.factory_id = p_factory AND r.status IN ('accepted', 'rejected')

    UNION ALL
    SELECT CASE WHEN sr.kind = 'outlet' THEN 'retail' ELSE 'marketer' END,
           d.dispatch_number,
           d.created_at,
           sr.full_name,
           (SELECT string_agg(public._sale_line_name(p.name, i.jar_mode) || ' × ' || trim(to_char(i.quantity, 'FM999G999G990D###')), ', ' ORDER BY p.name)
              FROM stock_dispatch_items i JOIN products p ON p.id = i.product_id
             WHERE i.dispatch_id = d.id),
           (SELECT COALESCE(SUM(i.quantity), 0) FROM stock_dispatch_items i WHERE i.dispatch_id = d.id),
           d.status::text,
           (SELECT COALESCE(NULLIF(pf.full_name, ''), pf.email) FROM profiles pf WHERE pf.id = d.created_by)
      FROM stock_dispatches d
      JOIN sales_reps sr ON sr.id = d.sales_rep_id
     WHERE d.factory_id = p_factory AND d.status <> 'reversed'

    UNION ALL
    SELECT CASE WHEN c.registered THEN 'distributor' ELSE 'sale' END,
           s.invoice_number,
           COALESCE(orig.at, s.created_at),
           COALESCE(c.name, s.customer_name, 'Walk-in'),
           (SELECT string_agg(public._sale_line_name(p.name, i.jar_mode) || ' × ' || trim(to_char(i.quantity, 'FM999G999G990D###')), ', ' ORDER BY p.name)
              FROM sale_items i JOIN products p ON p.id = i.product_id
             WHERE i.sale_id = s.id),
           (SELECT COALESCE(SUM(i.quantity), 0) FROM sale_items i WHERE i.sale_id = s.id),
           CASE WHEN s.status = 'posted' AND orig.at IS NOT NULL THEN 'corrected' ELSE s.status::text END,
           (SELECT COALESCE(NULLIF(pf.full_name, ''), pf.email) FROM profiles pf WHERE pf.id = s.created_by)
      FROM sales s
      LEFT JOIN customers c ON c.id = s.customer_id
      LEFT JOIN LATERAL public._correction_origin_at(s.factory_id, s.remarks) orig(at) ON true
     WHERE s.factory_id = p_factory AND s.sales_rep_id IS NULL AND s.deleted_at IS NULL

    UNION ALL
    -- Stock corrections and counts on finished goods: one row per reference
    -- and person (a count touching several products is one row).
    SELECT 'adjusted',
           COALESCE(m.reference, 'Adjustment'),
           MIN(m.created_at),
           CASE WHEN bool_and(m.movement_type = 'opening_balance') THEN 'Balance brought forward'
                ELSE 'Stock correction' END,
           string_agg(p.name || ' ' || CASE WHEN m.quantity > 0 THEN '+' ELSE '' END
                      || trim(to_char(m.quantity, 'FM999G999G990D###')), ', ' ORDER BY p.name),
           SUM(m.quantity),
           'posted'::text,
           (SELECT COALESCE(NULLIF(pf.full_name, ''), pf.email) FROM profiles pf WHERE pf.id = m.user_id)
      FROM inventory_movements m
      JOIN products p ON p.id = m.product_id AND p.product_type = 'finished'
     WHERE m.factory_id = p_factory
       AND m.movement_type IN ('adjusted', 'damaged', 'opening_balance')
     GROUP BY COALESCE(m.reference, 'Adjustment'), m.user_id,
              (m.created_at AT TIME ZONE 'Africa/Lagos')::date

    UNION ALL
    -- Chairman's gifts (2026-11-14).
    SELECT 'gift',
           g.gift_number,
           public._gift_at(g.gift_date, g.created_at),
           'Chairman''s gift' || COALESCE(' — ' || NULLIF(btrim(g.recipient), ''), ''),
           (SELECT string_agg(p.name || ' × ' || trim(to_char(i.quantity, 'FM999G999G990D###')), ', ' ORDER BY p.name)
              FROM chairmans_gift_items i JOIN products p ON p.id = i.product_id WHERE i.gift_id = g.id),
           (SELECT COALESCE(SUM(i.quantity), 0) FROM chairmans_gift_items i WHERE i.gift_id = g.id),
           g.status,
           (SELECT COALESCE(NULLIF(pf.full_name, ''), pf.email) FROM profiles pf WHERE pf.id = g.created_by)
      FROM chairmans_gifts g
     WHERE g.factory_id = p_factory

    UNION ALL
    -- Marketer / Retail Shop returns (2026-11-19).
    SELECT 'returned',
           x.return_number,
           public._gift_at(x.return_date, COALESCE(x.received_at, x.created_at)),
           sr.full_name,
           (SELECT string_agg(public._sale_line_name(p.name, i.jar_mode) || ' × ' || trim(to_char(i.quantity_returned, 'FM999G999G990D###')), ', ' ORDER BY p.name)
              FROM rep_return_items i JOIN products p ON p.id = i.product_id WHERE i.rep_return_id = x.id),
           (SELECT COALESCE(SUM(i.quantity_returned), 0) FROM rep_return_items i WHERE i.rep_return_id = x.id),
           x.status::text,
           (SELECT COALESCE(NULLIF(pf.full_name, ''), pf.email) FROM profiles pf WHERE pf.id = x.received_by)
      FROM rep_returns x
      JOIN sales_reps sr ON sr.id = x.sales_rep_id
     WHERE x.factory_id = p_factory AND x.status::text <> 'cancelled'

    UNION ALL
    -- Distributor / customer returns (2026-11-19): one row per return
    -- (SR-...-1, SR-...-2 are the lines of one SR-...).
    SELECT 'customer_return',
           regexp_replace(r.return_number, '^(SR-[0-9]{8}-[0-9]+)-[0-9]+$', '\1'),
           MIN(public._gift_at(r.return_date, COALESCE(r.inspected_at, r.received_at, r.created_at))),
           COALESCE(c.name, MAX(s.customer_name), 'Customer'),
           string_agg(p.name || ' × ' || trim(to_char(r.quantity_returned, 'FM999G999G990D###')), ', ' ORDER BY p.name),
           SUM(r.quantity_returned),
           MIN(r.status::text),
           (SELECT COALESCE(NULLIF(pf.full_name, ''), pf.email) FROM profiles pf WHERE pf.id = MIN(r.received_by::text)::uuid)
      FROM sales_returns r
      JOIN products p ON p.id = r.product_id
      LEFT JOIN customers c ON c.id = r.customer_id
      LEFT JOIN sales s ON s.id = r.sale_id
     WHERE r.factory_id = p_factory AND r.sales_rep_id IS NULL AND r.status::text <> 'cancelled'
     GROUP BY 2, r.customer_id, c.name

    UNION ALL
    -- Empty dispenser jugs handed in (2026-11-19).
    SELECT 'jugs_returned',
           j.reference,
           j.recorded_at,
           COALESCE(sr.full_name, c.name),
           'Empty ' || ct.name || ' × ' || trim(to_char(j.quantity_claimed, 'FM999G999G990'))
             || CASE WHEN j.status = 'verified' THEN ' (QC counted ' || trim(to_char(j.quantity_received, 'FM999G999G990')) || ')'
                     ELSE '' END,
           j.quantity_claimed,
           j.status,
           (SELECT COALESCE(NULLIF(pf.full_name, ''), pf.email) FROM profiles pf WHERE pf.id = j.recorded_by)
      FROM jug_returns j
      JOIN container_types ct ON ct.id = j.container_type_id
      LEFT JOIN sales_reps sr ON sr.id = j.sales_rep_id
      LEFT JOIN customers c ON c.id = j.customer_id
     WHERE j.factory_id = p_factory AND j.status <> 'cancelled'

    UNION ALL
    -- Postings between Kubwa and Lugbe (2026-12-04): out of this Warehouse,
    -- or into it from the other factory.
    SELECT CASE WHEN t.from_factory_id = p_factory THEN 'transfer_out' ELSE 'transfer_in' END,
           t.transfer_number,
           public._gift_at(t.transfer_date, t.created_at),
           (SELECT f.name FROM factories f
             WHERE f.id = CASE WHEN t.from_factory_id = p_factory THEN t.to_factory_id ELSE t.from_factory_id END),
           (SELECT string_agg(p.name || ' × ' || trim(to_char(i.quantity, 'FM999G999G990D###')), ', ' ORDER BY p.name)
              FROM factory_transfer_items i
              JOIN products p ON p.id = CASE WHEN t.from_factory_id = p_factory THEN i.from_product_id ELSE i.to_product_id END
             WHERE i.transfer_id = t.id),
           (SELECT COALESCE(SUM(i.quantity), 0) FROM factory_transfer_items i WHERE i.transfer_id = t.id),
           t.status,
           (SELECT COALESCE(NULLIF(pf.full_name, ''), pf.email) FROM profiles pf WHERE pf.id = t.created_by)
      FROM factory_transfers t
     WHERE (t.from_factory_id = p_factory OR t.to_factory_id = p_factory) AND t.status <> 'cancelled'
  ) a(k, ref, ts, pty, its, qty, st, who)
  WHERE (a.ts AT TIME ZONE 'Africa/Lagos')::date BETWEEN p_from AND p_to
  ORDER BY a.ts DESC
  LIMIT 2000;
END;
$fn$;

NOTIFY pgrst, 'reload schema';
