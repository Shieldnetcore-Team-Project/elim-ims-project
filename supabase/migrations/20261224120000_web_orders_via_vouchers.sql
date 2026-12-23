-- Bookings go straight to Delivery Vouchers (Kubwa) for review: Accounts
-- confirms the order, checks the receipt and approves the payment there, so the
-- web-vouchers rights count for those actions, and Accounts sees every booking.
CREATE OR REPLACE FUNCTION public.web_staff_order(p_id uuid, p_module public.module_key, p_action public.action_key)
RETURNS web_orders
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE o web_orders;
BEGIN
  IF NOT (coalesce(has_permission(auth.uid(), p_module, p_action), false)
          OR (p_module = 'web-orders'::public.module_key
              AND coalesce(has_permission(auth.uid(), 'web-vouchers'::public.module_key, p_action), false))) THEN
    RAISE EXCEPTION 'You do not have permission to do this.' USING ERRCODE = '42501';
  END IF;
  SELECT * INTO o FROM web_orders WHERE id = p_id FOR UPDATE;
  IF o.id IS NULL THEN RAISE EXCEPTION 'Order not found.'; END IF;
  RETURN o;
END $$;
REVOKE ALL ON FUNCTION public.web_staff_order(uuid, public.module_key, public.action_key) FROM PUBLIC, anon, authenticated;

DROP POLICY IF EXISTS "accounts reads paid web orders" ON public.web_orders;
DROP POLICY IF EXISTS "accounts reads web orders" ON public.web_orders;
CREATE POLICY "accounts reads web orders" ON public.web_orders FOR SELECT TO authenticated
  USING (public.has_permission(auth.uid(), 'web-vouchers'::public.module_key, 'view'::public.action_key));
DROP POLICY IF EXISTS "accounts reads web receipts" ON public.web_receipts;
CREATE POLICY "accounts reads web receipts" ON public.web_receipts FOR SELECT TO authenticated
  USING (public.has_permission(auth.uid(), 'web-vouchers'::public.module_key, 'view'::public.action_key));
DROP POLICY IF EXISTS "accounts reads web order events" ON public.web_order_events;
CREATE POLICY "accounts reads web order events" ON public.web_order_events FOR SELECT TO authenticated
  USING (public.has_permission(auth.uid(), 'web-vouchers'::public.module_key, 'view'::public.action_key));

INSERT INTO public.role_permissions (role, module, action)
SELECT r.role, 'web-vouchers'::public.module_key, r.action::public.action_key
FROM (VALUES ('accountant','confirm'), ('accountant','approve')) AS r(role, action)
WHERE EXISTS (SELECT 1 FROM public.roles WHERE slug = r.role)
ON CONFLICT DO NOTHING;
NOTIFY pgrst, 'reload schema';
