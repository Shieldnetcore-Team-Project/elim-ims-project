-- The Delivery Vouchers page is gone: Sales Manager prints the driver's voucher
-- and marks orders delivered, so web-orders "edit" counts for those too.
CREATE OR REPLACE FUNCTION public.web_staff_order(p_id uuid, p_module public.module_key, p_action public.action_key)
RETURNS web_orders
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE o web_orders;
BEGIN
  IF NOT (coalesce(has_permission(auth.uid(), p_module, p_action), false)
          OR (p_module = 'web-orders'::public.module_key
              AND coalesce(has_permission(auth.uid(), 'web-vouchers'::public.module_key, p_action), false))
          OR (p_module = 'web-vouchers'::public.module_key
              AND coalesce(has_permission(auth.uid(), 'web-orders'::public.module_key, 'edit'::public.action_key), false))) THEN
    RAISE EXCEPTION 'You do not have permission to do this.' USING ERRCODE = '42501';
  END IF;
  SELECT * INTO o FROM web_orders WHERE id = p_id FOR UPDATE;
  IF o.id IS NULL THEN RAISE EXCEPTION 'Order not found.'; END IF;
  RETURN o;
END $$;
REVOKE ALL ON FUNCTION public.web_staff_order(uuid, public.module_key, public.action_key) FROM PUBLIC, anon, authenticated;
