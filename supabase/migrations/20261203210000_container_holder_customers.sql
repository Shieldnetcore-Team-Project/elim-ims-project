-- ============================================================================
-- QC jug movement: customer and Distributor/Office Delivery names (3 Dec 2026)
-- ----------------------------------------------------------------------------
-- User (2026-12-03): "office delivery is not coming up in the dropdown for
-- stella dauda quality control jug movement". The Record container movement
-- box read the customers table straight, which QC staff without Customers
-- rights cannot see. container_holder_customers(factory) gives the names the
-- box needs (id, name, marketer, registered = Distributor/Office Delivery)
-- to anyone who may record a jug return or issue (distribution create, as
-- record_container_movement), or who may read customers / see jugs.
-- Read only. Idempotent.
-- ============================================================================

CREATE OR REPLACE FUNCTION public.container_holder_customers(p_factory uuid)
RETURNS TABLE(id uuid, name text, sales_rep_id uuid, registered boolean)
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public AS $$
#variable_conflict use_column
DECLARE v_uid uuid := auth.uid();
BEGIN
  IF NOT (public.has_permission(v_uid, 'distribution'::module_key, 'create'::action_key)
          OR public.has_permission(v_uid, 'distribution'::module_key, 'view'::action_key)
          OR public.has_permission(v_uid, 'customers'::module_key, 'view'::action_key)
          OR public.has_permission(v_uid, 'goods-receiving'::module_key, 'submit'::action_key)) THEN
    RAISE EXCEPTION 'Insufficient permissions';
  END IF;
  IF NOT public._works_in_factory(v_uid, p_factory) THEN RAISE EXCEPTION 'Insufficient permissions'; END IF;
  RETURN QUERY
  SELECT c.id, c.name::text, c.sales_rep_id, COALESCE(c.registered, false)
    FROM customers c
   WHERE c.factory_id = p_factory AND c.removed_at IS NULL
   ORDER BY c.name;
END;
$$;
REVOKE ALL ON FUNCTION public.container_holder_customers(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.container_holder_customers(uuid) TO authenticated;

NOTIFY pgrst, 'reload schema';
