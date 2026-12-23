-- ============================================================================
-- Online orders from the public website
--
--   website booking -> Sales Manager confirms -> customer uploads payment
--   receipt -> Sales Manager approves the payment -> Accounting prints the
--   delivery voucher for the driver -> delivered
--
-- Full payment is required before a voucher can be issued.
--
-- The website is not a signed-in user. It calls the web_site_* functions with
-- the public key plus a secret only its server knows (web_settings.api_key_hash).
-- Staff read the tables through row level security and change them only
-- through the functions below, which check permissions.
--
-- These orders are kept apart from public.sales: nothing here posts to sales,
-- stock or the cash ledger.
-- ============================================================================

CREATE SEQUENCE IF NOT EXISTS public.web_order_number;
CREATE SEQUENCE IF NOT EXISTS public.web_voucher_number;

CREATE TABLE public.web_orders (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  order_reference text NOT NULL UNIQUE,
  created_at timestamptz NOT NULL DEFAULT now(),
  status text NOT NULL DEFAULT 'NEW'
    CHECK (status IN ('NEW','ACCEPTED','PROCESSING','READY_FOR_DISPATCH','DISPATCHED','DELIVERED','REJECTED')),
  payment_status text NOT NULL DEFAULT 'UNPAID'
    CHECK (payment_status IN ('UNPAID','SUBMITTED','APPROVED','REJECTED')),
  customer jsonb NOT NULL,
  items jsonb NOT NULL,
  subtotal numeric(14,2) NOT NULL CHECK (subtotal >= 0),
  delivery_fee numeric(14,2) NOT NULL CHECK (delivery_fee >= 0),
  total_amount numeric(14,2) NOT NULL CHECK (total_amount >= 0),
  rejection_reason text,
  payment_note text,
  amount_paid numeric(14,2),
  confirmed_at timestamptz,
  confirmed_by uuid,
  paid_at timestamptz,
  paid_by uuid,
  voucher_number text UNIQUE,
  voucher_issued_at timestamptz,
  voucher_issued_by uuid,
  driver_name text,
  driver_phone text,
  vehicle_plate text,
  delivered_at timestamptz
);
CREATE INDEX web_orders_created_idx ON public.web_orders (created_at DESC);

CREATE TABLE public.web_order_events (
  id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  order_id uuid NOT NULL REFERENCES public.web_orders(id) ON DELETE CASCADE,
  status text NOT NULL,
  notes text, -- shown to the customer
  changed_at timestamptz NOT NULL DEFAULT now(),
  changed_by uuid
);

-- Receipt files, apart from the orders so that listing orders stays light.
CREATE TABLE public.web_receipts (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  order_id uuid NOT NULL REFERENCES public.web_orders(id) ON DELETE CASCADE,
  file_name text NOT NULL,
  mime_type text NOT NULL CHECK (mime_type IN ('image/jpeg','image/png','application/pdf')),
  content_base64 text NOT NULL,
  uploaded_at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX web_receipts_order_idx ON public.web_receipts (order_id);

CREATE TABLE public.web_inquiries (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  reference text NOT NULL UNIQUE,
  created_at timestamptz NOT NULL DEFAULT now(),
  details jsonb NOT NULL
);

-- One row. The bank account customers transfer to, and the website's key.
CREATE TABLE public.web_settings (
  id boolean PRIMARY KEY DEFAULT true CHECK (id),
  bank_name text NOT NULL DEFAULT '',
  account_name text NOT NULL DEFAULT '',
  account_number text NOT NULL DEFAULT '',
  api_key_hash text
);
INSERT INTO public.web_settings DEFAULT VALUES;

-- ---------------------------------------------------------------- access
ALTER TABLE public.web_orders ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.web_order_events ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.web_receipts ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.web_inquiries ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.web_settings ENABLE ROW LEVEL SECURITY;

REVOKE ALL ON public.web_orders, public.web_order_events, public.web_receipts,
  public.web_inquiries, public.web_settings FROM anon, authenticated;
GRANT SELECT ON public.web_orders, public.web_order_events, public.web_receipts,
  public.web_inquiries TO authenticated;
GRANT SELECT (id, bank_name, account_name, account_number) ON public.web_settings TO authenticated;

CREATE POLICY "sales manager reads web orders" ON public.web_orders FOR SELECT TO authenticated
  USING (public.has_permission(auth.uid(), 'web-orders'::public.module_key, 'view'::public.action_key));
-- Accounting sees an order only once its payment is approved.
CREATE POLICY "accounts reads paid web orders" ON public.web_orders FOR SELECT TO authenticated
  USING (payment_status = 'APPROVED' AND public.has_permission(auth.uid(), 'web-vouchers'::public.module_key, 'view'::public.action_key));
CREATE POLICY "read web order events" ON public.web_order_events FOR SELECT TO authenticated
  USING (public.has_permission(auth.uid(), 'web-orders'::public.module_key, 'view'::public.action_key));
CREATE POLICY "read web receipts" ON public.web_receipts FOR SELECT TO authenticated
  USING (public.has_permission(auth.uid(), 'web-orders'::public.module_key, 'view'::public.action_key));
CREATE POLICY "read web inquiries" ON public.web_inquiries FOR SELECT TO authenticated
  USING (public.has_permission(auth.uid(), 'web-orders'::public.module_key, 'view'::public.action_key));
CREATE POLICY "read web settings" ON public.web_settings FOR SELECT TO authenticated
  USING (public.has_permission(auth.uid(), 'web-orders'::public.module_key, 'view'::public.action_key));

INSERT INTO public.role_permissions (role, module, action)
SELECT r.role, r.module::public.module_key, r.action::public.action_key
FROM (VALUES
  ('sales_manager','web-orders','view'),
  ('sales_manager','web-orders','confirm'),
  ('sales_manager','web-orders','approve'),
  ('sales_manager','web-orders','edit'),
  ('accountant','web-vouchers','view'),
  ('accountant','web-vouchers','print'),
  ('accountant','web-vouchers','edit')
) AS r(role, module, action)
WHERE EXISTS (SELECT 1 FROM public.roles WHERE slug = r.role)
ON CONFLICT DO NOTHING;

-- ---------------------------------------------------------------- website side
CREATE FUNCTION public.web_check_key(p_key text) RETURNS void
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public AS $$
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM web_settings
    WHERE api_key_hash = encode(sha256(convert_to(coalesce(p_key,''),'UTF8')),'hex')
  ) THEN
    RAISE EXCEPTION 'Not allowed' USING ERRCODE = '42501';
  END IF;
END $$;

-- What the customer may see about an order. No staff details.
CREATE FUNCTION public.web_public_order(p_id uuid) RETURNS jsonb
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public AS $$
  SELECT jsonb_strip_nulls(jsonb_build_object(
    'orderReference', o.order_reference,
    'createdAt', o.created_at,
    'status', o.status,
    'statusHistory', coalesce((SELECT jsonb_agg(jsonb_strip_nulls(jsonb_build_object(
        'status', e.status, 'changedAt', e.changed_at, 'notes', e.notes)) ORDER BY e.id)
        FROM web_order_events e WHERE e.order_id = o.id), '[]'::jsonb),
    'rejectionReason', o.rejection_reason,
    'paymentStatus', o.payment_status,
    'paymentNote', o.payment_note,
    'bankAccount', (SELECT jsonb_build_object('bankName', s.bank_name, 'accountName', s.account_name,
        'accountNumber', s.account_number) FROM web_settings s WHERE s.account_number <> ''),
    'customer', o.customer,
    'items', o.items,
    'subtotal', o.subtotal,
    'deliveryFee', o.delivery_fee,
    'totalAmount', o.total_amount
  ))
  FROM web_orders o WHERE o.id = p_id;
$$;

-- Order id for a reference + phone (last 10 digits), else NULL.
CREATE FUNCTION public.web_match_order(p_ref text, p_phone text) RETURNS uuid
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public AS $$
  SELECT id FROM web_orders
  WHERE order_reference = upper(trim(p_ref))
    AND length(regexp_replace(p_phone, '\D', '', 'g')) >= 7
    AND right(regexp_replace(customer->>'phoneNumber', '\D', '', 'g'), 10)
      = right(regexp_replace(p_phone, '\D', '', 'g'), 10);
$$;

CREATE FUNCTION public.web_site_create_order(p_key text, p_order jsonb) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE v_id uuid;
BEGIN
  PERFORM web_check_key(p_key);
  INSERT INTO web_orders (order_reference, customer, items, subtotal, delivery_fee, total_amount)
  VALUES (
    'ELM-WEB-' || to_char(now() AT TIME ZONE 'Africa/Lagos', 'YYYY') || '-'
      || lpad(nextval('web_order_number')::text, 6, '0'),
    p_order->'customer', p_order->'items',
    (p_order->>'subtotal')::numeric, (p_order->>'deliveryFee')::numeric, (p_order->>'totalAmount')::numeric
  ) RETURNING id INTO v_id;
  INSERT INTO web_order_events (order_id, status, notes) VALUES (v_id, 'NEW', 'Booking received from website.');
  RETURN web_public_order(v_id);
END $$;

CREATE FUNCTION public.web_site_find_order(p_key text, p_ref text, p_phone text) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
BEGIN
  PERFORM web_check_key(p_key);
  RETURN web_public_order(web_match_order(p_ref, p_phone));
END $$;

CREATE FUNCTION public.web_site_submit_receipt(
  p_key text, p_ref text, p_phone text, p_file_name text, p_mime text, p_base64 text
) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE o web_orders;
BEGIN
  PERFORM web_check_key(p_key);
  SELECT * INTO o FROM web_orders WHERE id = web_match_order(p_ref, p_phone) FOR UPDATE;
  IF o.id IS NULL THEN RETURN NULL; END IF;
  IF o.status = 'REJECTED' THEN RAISE EXCEPTION 'This booking was not accepted, so no payment is needed.'; END IF;
  IF o.payment_status = 'APPROVED' THEN RAISE EXCEPTION 'Payment for this booking is already confirmed.'; END IF;
  IF (SELECT count(*) FROM web_receipts WHERE order_id = o.id) >= 5 THEN
    RAISE EXCEPTION 'Too many receipts for this booking. Please call the order desk.';
  END IF;
  IF length(p_base64) > 6000000 THEN RAISE EXCEPTION 'The file is too large.'; END IF;
  INSERT INTO web_receipts (order_id, file_name, mime_type, content_base64)
  VALUES (o.id, left(p_file_name, 120), p_mime, p_base64);
  UPDATE web_orders SET payment_status = 'SUBMITTED', payment_note = NULL WHERE id = o.id;
  INSERT INTO web_order_events (order_id, status, notes) VALUES (o.id, o.status, 'Payment receipt uploaded.');
  RETURN web_public_order(o.id);
END $$;

CREATE FUNCTION public.web_site_create_inquiry(p_key text, p_details jsonb) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE v_ref text := 'ELM-ENQ-' || upper(substr(replace(gen_random_uuid()::text,'-',''),1,10));
BEGIN
  PERFORM web_check_key(p_key);
  INSERT INTO web_inquiries (reference, details) VALUES (v_ref, p_details);
  RETURN jsonb_build_object('reference', v_ref);
END $$;

-- ---------------------------------------------------------------- staff side
-- Locks the order and checks the caller's right.
CREATE FUNCTION public.web_staff_order(p_id uuid, p_module public.module_key, p_action public.action_key)
RETURNS web_orders
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE o web_orders;
BEGIN
  IF NOT coalesce(has_permission(auth.uid(), p_module, p_action), false) THEN
    RAISE EXCEPTION 'You do not have permission to do this.' USING ERRCODE = '42501';
  END IF;
  SELECT * INTO o FROM web_orders WHERE id = p_id FOR UPDATE;
  IF o.id IS NULL THEN RAISE EXCEPTION 'Order not found.'; END IF;
  RETURN o;
END $$;

CREATE FUNCTION public.web_log(p_id uuid, p_status text, p_notes text) RETURNS void
LANGUAGE sql SECURITY DEFINER SET search_path = public AS $$
  INSERT INTO web_order_events (order_id, status, notes, changed_by) VALUES (p_id, p_status, p_notes, auth.uid());
$$;

CREATE FUNCTION public.web_confirm_order(p_id uuid) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE o web_orders := web_staff_order(p_id, 'web-orders', 'confirm');
BEGIN
  IF o.status <> 'NEW' THEN RAISE EXCEPTION 'Only a new order can be confirmed.'; END IF;
  UPDATE web_orders SET status = 'ACCEPTED', confirmed_at = now(), confirmed_by = auth.uid() WHERE id = p_id;
  PERFORM web_log(p_id, 'ACCEPTED', 'Your order is confirmed. Please pay and upload your receipt.');
END $$;

CREATE FUNCTION public.web_reject_order(p_id uuid, p_reason text) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE o web_orders := web_staff_order(p_id, 'web-orders', 'confirm');
BEGIN
  IF o.status NOT IN ('NEW','ACCEPTED') THEN RAISE EXCEPTION 'This order can no longer be rejected.'; END IF;
  IF trim(coalesce(p_reason,'')) = '' THEN RAISE EXCEPTION 'Give a reason.'; END IF;
  UPDATE web_orders SET status = 'REJECTED', rejection_reason = trim(p_reason) WHERE id = p_id;
  PERFORM web_log(p_id, 'REJECTED', trim(p_reason));
END $$;

CREATE FUNCTION public.web_review_payment(p_id uuid, p_approve boolean, p_amount numeric, p_note text) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE o web_orders := web_staff_order(p_id, 'web-orders', 'approve');
BEGIN
  IF o.payment_status <> 'SUBMITTED' THEN RAISE EXCEPTION 'There is no receipt waiting for review.'; END IF;
  IF p_approve THEN
    IF o.status <> 'ACCEPTED' THEN RAISE EXCEPTION 'Confirm the order before approving its payment.'; END IF;
    IF coalesce(p_amount, 0) < o.total_amount THEN
      RAISE EXCEPTION 'Full payment is required: the order total is %.', o.total_amount;
    END IF;
    UPDATE web_orders SET payment_status = 'APPROVED', status = 'PROCESSING', amount_paid = p_amount,
      payment_note = NULL, paid_at = now(), paid_by = auth.uid() WHERE id = p_id;
    PERFORM web_log(p_id, 'PROCESSING', 'Payment confirmed. Your order is being prepared.');
  ELSE
    IF trim(coalesce(p_note,'')) = '' THEN RAISE EXCEPTION 'Tell the customer why the receipt was not accepted.'; END IF;
    UPDATE web_orders SET payment_status = 'REJECTED', payment_note = trim(p_note) WHERE id = p_id;
    PERFORM web_log(p_id, o.status, 'Payment receipt not accepted: ' || trim(p_note));
  END IF;
END $$;

CREATE FUNCTION public.web_mark_ready(p_id uuid) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE o web_orders := web_staff_order(p_id, 'web-orders', 'edit');
BEGIN
  IF o.status <> 'PROCESSING' THEN RAISE EXCEPTION 'Only an order being prepared can be marked ready.'; END IF;
  UPDATE web_orders SET status = 'READY_FOR_DISPATCH' WHERE id = p_id;
  PERFORM web_log(p_id, 'READY_FOR_DISPATCH', 'Your order is ready.');
END $$;

-- First call gives the voucher its number; later calls are reprints and may
-- correct the driver.
CREATE FUNCTION public.web_issue_voucher(p_id uuid, p_driver text, p_driver_phone text, p_vehicle text)
RETURNS text
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE o web_orders := web_staff_order(p_id, 'web-vouchers', 'print'); v_no text;
BEGIN
  IF o.payment_status <> 'APPROVED' THEN RAISE EXCEPTION 'Payment has not been confirmed.'; END IF;
  IF o.status = 'DELIVERED' THEN RETURN o.voucher_number; END IF;
  IF trim(coalesce(p_driver,'')) = '' THEN RAISE EXCEPTION 'Enter the driver''s name.'; END IF;
  v_no := coalesce(o.voucher_number,
    'WV-' || to_char(now() AT TIME ZONE 'Africa/Lagos', 'YYYY') || '-'
      || lpad(nextval('web_voucher_number')::text, 5, '0'));
  UPDATE web_orders SET voucher_number = v_no,
    voucher_issued_at = coalesce(voucher_issued_at, now()),
    voucher_issued_by = coalesce(voucher_issued_by, auth.uid()),
    driver_name = trim(p_driver), driver_phone = trim(p_driver_phone), vehicle_plate = trim(p_vehicle),
    status = 'DISPATCHED'
  WHERE id = p_id;
  IF o.status <> 'DISPATCHED' THEN
    PERFORM web_log(p_id, 'DISPATCHED', 'Your order has been released to the driver.');
  END IF;
  RETURN v_no;
END $$;

CREATE FUNCTION public.web_mark_delivered(p_id uuid) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE o web_orders := web_staff_order(p_id, 'web-vouchers', 'edit');
BEGIN
  IF o.status <> 'DISPATCHED' THEN RAISE EXCEPTION 'Only a dispatched order can be marked delivered.'; END IF;
  UPDATE web_orders SET status = 'DELIVERED', delivered_at = now() WHERE id = p_id;
  PERFORM web_log(p_id, 'DELIVERED', 'Delivered.');
END $$;

CREATE FUNCTION public.web_set_bank_account(p_bank text, p_name text, p_number text) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
BEGIN
  IF NOT coalesce(has_permission(auth.uid(), 'web-orders'::public.module_key, 'approve'::public.action_key), false) THEN
    RAISE EXCEPTION 'You do not have permission to do this.' USING ERRCODE = '42501';
  END IF;
  UPDATE web_settings SET bank_name = trim(p_bank), account_name = trim(p_name),
    account_number = trim(p_number) WHERE id;
END $$;

-- Functions are executable by everyone by default: close that, then open each
-- to the callers that need it. Helpers stay closed.
REVOKE ALL ON FUNCTION
  public.web_check_key(text), public.web_public_order(uuid), public.web_match_order(text, text),
  public.web_site_create_order(text, jsonb), public.web_site_find_order(text, text, text),
  public.web_site_submit_receipt(text, text, text, text, text, text),
  public.web_site_create_inquiry(text, jsonb),
  public.web_staff_order(uuid, public.module_key, public.action_key), public.web_log(uuid, text, text),
  public.web_confirm_order(uuid), public.web_reject_order(uuid, text),
  public.web_review_payment(uuid, boolean, numeric, text), public.web_mark_ready(uuid),
  public.web_issue_voucher(uuid, text, text, text), public.web_mark_delivered(uuid),
  public.web_set_bank_account(text, text, text)
FROM PUBLIC, anon, authenticated;

GRANT EXECUTE ON FUNCTION
  public.web_site_create_order(text, jsonb), public.web_site_find_order(text, text, text),
  public.web_site_submit_receipt(text, text, text, text, text, text),
  public.web_site_create_inquiry(text, jsonb)
TO anon;

GRANT EXECUTE ON FUNCTION
  public.web_confirm_order(uuid), public.web_reject_order(uuid, text),
  public.web_review_payment(uuid, boolean, numeric, text), public.web_mark_ready(uuid),
  public.web_issue_voucher(uuid, text, text, text), public.web_mark_delivered(uuid),
  public.web_set_bank_account(text, text, text)
TO authenticated;
