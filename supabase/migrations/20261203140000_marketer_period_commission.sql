-- ============================================================================
-- Marketer commission on remittances: monthly, against the monthly target
-- (3 Dec 2026)
-- ----------------------------------------------------------------------------
-- User (2026-12-03), on Finance -> Performance & commission: "implement the
-- commission logic, so that all marketers commission will show ...
-- 11,019,900 x 100 / 22,000,000".
-- Achievement is no longer worked out day by day against what was posted
-- that day (a remittance on a day with no posting had no target). Per
-- marketer per MONTH:
--   target      = the marketer's monthly target: 22,000,000 (Status A, and
--                 any marketer without a status), 11,000,000 (Status B) --
--                 the same targets as the monthly tier commission
--   achieved    = total remitted in the month x 100 / target
--                 e.g. 11,019,900 x 100 / 22,000,000 = 50.09%
--   band        = 50-59.99% -> 50, 60-69.99% -> 60 ... 100%+ -> 100, <50 -> 0
--   commission  = total remitted x the marketer's rate % x band %
-- Every active marketer of the factory is listed for each month in the range
-- (and any other marketer with activity). Posted / returned are shown for
-- reference. marketer_daily_commission stays for the day-by-day breakdown.
-- ============================================================================

CREATE OR REPLACE FUNCTION public.marketer_period_commission(p_factory uuid, p_from date, p_to date)
RETURNS TABLE(month date, sales_rep_id uuid, marketer text, code text, tier text, rate numeric,
              posted numeric, returned numeric, target numeric, remitted numeric, achievement numeric,
              band numeric, full_commission numeric, commission numeric)
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public AS $$
#variable_conflict use_column
BEGIN
  IF NOT (public.has_permission(auth.uid(), 'finance'::module_key, 'view'::action_key)
          OR public.has_permission(auth.uid(), 'marketer-accounts'::module_key, 'view'::action_key)
          OR public.has_permission(auth.uid(), 'payments'::module_key, 'view'::action_key)) THEN
    RAISE EXCEPTION 'Insufficient permissions';
  END IF;
  IF NOT public._works_in_factory(auth.uid(), p_factory) THEN RAISE EXCEPTION 'Insufficient permissions'; END IF;
  IF p_from IS NULL OR p_to IS NULL OR p_to < p_from THEN RAISE EXCEPTION 'Choose a valid date range'; END IF;
  IF p_to - p_from > 366 THEN RAISE EXCEPTION 'Choose at most one year'; END IF;
  RETURN QUERY
  WITH months AS (
    SELECT g::date AS mo
      FROM generate_series(date_trunc('month', p_from)::date, date_trunc('month', p_to)::date,
                           interval '1 month') g
  ), p AS (
    SELECT d.sales_rep_id AS rep, date_trunc('month', d.dispatch_date)::date AS mo, SUM(d.total_value) AS v
      FROM stock_dispatches d
     WHERE d.factory_id = p_factory AND d.status::text <> 'reversed' AND d.dispatch_date BETWEEN p_from AND p_to
     GROUP BY 1, 2
  ), b AS (
    SELECT r.sales_rep_id AS rep, date_trunc('month', r.return_date)::date AS mo,
           SUM(COALESCE(i.accepted_quantity, i.quantity_returned) * i.unit_price) AS v
      FROM rep_returns r JOIN rep_return_items i ON i.rep_return_id = r.id
     WHERE r.factory_id = p_factory AND r.status::text = 'completed' AND r.return_date BETWEEN p_from AND p_to
     GROUP BY 1, 2
  ), m AS (
    SELECT x.sales_rep_id AS rep, date_trunc('month', x.remittance_date)::date AS mo, SUM(x.amount) AS v
      FROM rep_remittances x
     WHERE x.factory_id = p_factory AND x.remittance_date BETWEEN p_from AND p_to
     GROUP BY 1, 2
  ), t AS (
    SELECT mo.mo, r.id AS rep, r.full_name, r.code, r.commission_tier, r.commission_rate AS rate,
           COALESCE(p.v, 0) AS posted, COALESCE(b.v, 0) AS returned,
           CASE r.commission_tier WHEN 'B' THEN 11000000::numeric ELSE 22000000::numeric END AS target,
           COALESCE(m.v, 0) AS remitted
      FROM months mo
      CROSS JOIN sales_reps r
      LEFT JOIN p ON p.rep = r.id AND p.mo = mo.mo
      LEFT JOIN b ON b.rep = r.id AND b.mo = mo.mo
      LEFT JOIN m ON m.rep = r.id AND m.mo = mo.mo
     WHERE r.factory_id = p_factory AND r.kind = 'rep'
       AND (r.status::text = 'active' OR p.rep IS NOT NULL OR b.rep IS NOT NULL OR m.rep IS NOT NULL)
  ), a AS (
    SELECT t.*, round(t.remitted / t.target * 100, 2) AS ach FROM t
  )
  SELECT a.mo, a.rep, a.full_name::text, a.code::text, a.commission_tier::text, a.rate, a.posted, a.returned,
         a.target, a.remitted, a.ach, public._commission_band(a.ach),
         round(a.remitted * a.rate / 100, 2),
         round(a.remitted * a.rate / 100 * public._commission_band(a.ach) / 100, 2)
    FROM a
   ORDER BY a.mo, a.full_name;
END;
$$;
REVOKE ALL ON FUNCTION public.marketer_period_commission(uuid, date, date) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.marketer_period_commission(uuid, date, date) TO authenticated;

NOTIFY pgrst, 'reload schema';
