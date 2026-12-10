-- ============================================================================
-- QC jug reports: every marketer, distributor / office delivery and the shop
-- ----------------------------------------------------------------------------
-- User (2026-12-10): "in quality control page - reports ... it should have
-- all marketers, distributors/office deliveries on the report when qc is
-- printing her report" -- on Empty Jug, Jugs collected and Jugs sold.
--
-- jug_party_list(factory, from, to): one row for each active marketer, the
-- Retail Shop, each registered distributor / office delivery (not removed),
-- and anyone else who held or moved jugs -- with their jug figures (0 where
-- nothing moved). Counted from container_movements as account_jugs:
--   opening   jugs held at the start of From
--   given     jugs taken to them in the dates (not counts / openings)
--   returned  empties returned in the dates
--   held      jugs with them at the end of To
-- Old and New Dispenser Jug as one. Read only. QC, Warehouse, Accounts.
-- Paste into the Supabase SQL Editor.
-- ============================================================================

CREATE OR REPLACE FUNCTION public.jug_party_list(p_factory uuid, p_from date, p_to date)
RETURNS TABLE(holder_type text, holder_id uuid, holder_name text, holder_code text, holder_kind text,
              opening numeric, given numeric, returned numeric, held numeric)
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public AS $fn$
#variable_conflict use_column
DECLARE v_uid uuid := auth.uid();
BEGIN
  IF NOT (public._qc_jug_collections_can_view(p_factory)
          OR ((public.has_permission(v_uid, 'finished-goods'::module_key, 'view'::action_key)
               OR public.has_permission(v_uid, 'distribution'::module_key, 'view'::action_key)
               OR public.has_permission(v_uid, 'finance'::module_key, 'view'::action_key))
              AND public._works_in_factory(v_uid, p_factory))) THEN
    RAISE EXCEPTION 'Insufficient permissions';
  END IF;
  IF p_from IS NULL OR p_to IS NULL OR p_from > p_to THEN RAISE EXCEPTION 'Choose a valid date range'; END IF;

  RETURN QUERY
  WITH jt AS (
    SELECT ct.id FROM container_types ct WHERE ct.factory_id = p_factory AND ct.name ~* 'jug|dispenser'
  ), mv AS (
    SELECT m.to_type AS ht, m.to_id AS hid, m.quantity AS q, m.source AS src,
           public._jug_day(m.created_at) AS d, true AS inbound
      FROM container_movements m
     WHERE m.factory_id = p_factory AND m.container_type_id IN (SELECT id FROM jt)
       AND m.to_type IN ('sales_rep', 'customer') AND m.to_id IS NOT NULL
    UNION ALL
    SELECT m.from_type, m.from_id, -m.quantity, m.source, public._jug_day(m.created_at), false
      FROM container_movements m
     WHERE m.factory_id = p_factory AND m.container_type_id IN (SELECT id FROM jt)
       AND m.from_type IN ('sales_rep', 'customer') AND m.from_id IS NOT NULL
  ), g AS (
    SELECT mv.ht, mv.hid,
           SUM(mv.q) FILTER (WHERE mv.d < p_from) AS opening,
           SUM(mv.q) FILTER (WHERE mv.inbound AND mv.src NOT IN ('count', 'issue') AND mv.d BETWEEN p_from AND p_to) AS given,
           SUM(-mv.q) FILTER (WHERE mv.src = 'return' AND mv.d BETWEEN p_from AND p_to) AS returned,
           SUM(mv.q) FILTER (WHERE mv.d <= p_to) AS held
      FROM mv GROUP BY mv.ht, mv.hid
  ), ids AS (
    SELECT 'sales_rep'::text AS ht, r.id AS hid FROM sales_reps r
     WHERE r.factory_id = p_factory AND r.status = 'active' AND r.kind IN ('rep', 'outlet')
    UNION
    SELECT 'customer', c.id FROM customers c
     WHERE c.factory_id = p_factory AND c.registered AND c.removed_at IS NULL
    UNION
    SELECT g.ht, g.hid FROM g
  )
  SELECT ids.ht, ids.hid,
         COALESCE(sr.full_name, c.name, '(unknown)')::text,
         COALESCE(sr.code, c.code)::text,
         CASE WHEN ids.ht = 'customer' THEN 'customer' ELSE COALESCE(sr.kind, 'rep') END::text,
         GREATEST(COALESCE(g.opening, 0), 0)::numeric,
         COALESCE(g.given, 0)::numeric,
         COALESCE(g.returned, 0)::numeric,
         GREATEST(COALESCE(g.held, 0), 0)::numeric
    FROM ids
    LEFT JOIN g ON g.ht = ids.ht AND g.hid = ids.hid
    LEFT JOIN sales_reps sr ON ids.ht = 'sales_rep' AND sr.id = ids.hid
    LEFT JOIN customers c ON ids.ht = 'customer' AND c.id = ids.hid
   ORDER BY 5, 3;
END;
$fn$;
REVOKE ALL ON FUNCTION public.jug_party_list(uuid, date, date) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.jug_party_list(uuid, date, date) TO authenticated;

NOTIFY pgrst, 'reload schema';
