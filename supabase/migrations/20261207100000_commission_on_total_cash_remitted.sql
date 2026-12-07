-- ============================================================================
-- Commission on total cash remitted: remittances + recovery (7 Dec 2026)
-- ----------------------------------------------------------------------------
-- User (2026-12-07): "yes commission be worked out on total cash remitted,
-- including recovery" -- the last column of the factory's commission sheet
-- (Cash sales + Recovery = Total cash remitted). Both factories.
--   recovery   customer payments on credit on the marketer's account, by
--              payment date -- the same rule as the sheet's Recovery column
--              (monthly_party_sheet): not paid at the point of sale, not
--              reversed or rejected. Accounts never enters these as
--              remittances too, so nothing counts twice.
--   marketer_period_commission        remitted = remittances + recovery; a new
--                                     last column gives the recovery in it
--   marketer_monthly_tier_commission  the same remitted
-- User, later the same day: nobody is assigned a target. Whoever remits enough
-- for Status C, B or A earns it, whatever status was chosen before:
--   _commission_status(remitted)  the highest status of which at least 50% is
--   reached -- C from 2,750,000, B from 5,500,000, A from 11,000,000 -- which
--   is also the one that pays most. Below that: no status, progress shown
--   against Status C, no commission.
--   commission = that status's commission x band, in both functions (the
--   monthly one paid only at 100% and capped remittances at goods posted).
-- Status targets, amounts and bands are unchanged; sales_reps.commission_tier
-- is kept but no longer read. Nothing is stored, so past months follow the new
-- rule as well. Needs 20261203190000. Idempotent.
-- ============================================================================

CREATE OR REPLACE FUNCTION public._marketer_recovery(p_factory uuid, p_from date, p_to date)
RETURNS TABLE(rep uuid, day date, amount numeric)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public AS $$
  SELECT p.account_rep_id, p.payment_date, p.amount
    FROM payments_received p
    JOIN sales_reps r ON r.id = p.account_rep_id AND r.kind = 'rep'
   WHERE p.factory_id = p_factory AND NOT p.at_point_of_sale
     AND p.status NOT IN ('reversed', 'rejected')
     AND p.payment_date BETWEEN p_from AND p_to;
$$;
REVOKE ALL ON FUNCTION public._marketer_recovery(uuid, date, date) FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION public._commission_status(p_remitted numeric)
RETURNS TABLE(tier text, target numeric, full_commission numeric, achievement numeric, band numeric, commission numeric)
LANGUAGE sql IMMUTABLE SET search_path = public AS $$
  SELECT CASE WHEN x.b > 0 THEN x.t END, x.tg,
         CASE WHEN x.b > 0 THEN x.amt ELSE 0::numeric END, x.ach, x.b, round(x.amt * x.b / 100, 2)
    FROM (SELECT s.t, s.tg, public._commission_tier_amount(s.t) AS amt, s.ach, public._commission_band(s.ach) AS b
            FROM (SELECT v.t, public._commission_tier_target(v.t) AS tg,
                         round(COALESCE(p_remitted, 0) / public._commission_tier_target(v.t) * 100, 2) AS ach
                    FROM (VALUES ('A'::text), ('B'), ('C')) v(t)) s) x
   ORDER BY (x.b > 0) DESC, CASE WHEN x.b > 0 THEN -x.tg ELSE x.tg END
   LIMIT 1;
$$;
REVOKE ALL ON FUNCTION public._commission_status(numeric) FROM PUBLIC, anon, authenticated;

-- A column is added, so the old version goes first.
DROP FUNCTION IF EXISTS public.marketer_period_commission(uuid, date, date);
CREATE OR REPLACE FUNCTION public.marketer_period_commission(p_factory uuid, p_from date, p_to date)
RETURNS TABLE(month date, sales_rep_id uuid, marketer text, code text, tier text, rate numeric,
              posted numeric, returned numeric, target numeric, remitted numeric, achievement numeric,
              band numeric, full_commission numeric, commission numeric, recovery numeric)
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
  ), c AS (
    SELECT v.rep, date_trunc('month', v.day)::date AS mo, SUM(v.amount) AS v
      FROM public._marketer_recovery(p_factory, p_from, p_to) v
     GROUP BY 1, 2
  ), t AS (
    SELECT mo.mo, r.id AS rep, r.full_name, r.code, r.commission_rate AS rate,
           COALESCE(p.v, 0) AS posted, COALESCE(b.v, 0) AS returned,
           COALESCE(m.v, 0) + COALESCE(c.v, 0) AS remitted, COALESCE(c.v, 0) AS recovery
      FROM months mo
      CROSS JOIN sales_reps r
      LEFT JOIN p ON p.rep = r.id AND p.mo = mo.mo
      LEFT JOIN b ON b.rep = r.id AND b.mo = mo.mo
      LEFT JOIN m ON m.rep = r.id AND m.mo = mo.mo
      LEFT JOIN c ON c.rep = r.id AND c.mo = mo.mo
     WHERE r.factory_id = p_factory AND r.kind = 'rep'
       AND (r.status::text = 'active' OR p.rep IS NOT NULL OR b.rep IS NOT NULL OR m.rep IS NOT NULL OR c.rep IS NOT NULL)
  )
  SELECT t.mo, t.rep, t.full_name::text, t.code::text, s.tier, t.rate, t.posted, t.returned,
         s.target, t.remitted, s.achievement, s.band, s.full_commission, s.commission, t.recovery
    FROM t CROSS JOIN LATERAL public._commission_status(t.remitted) s
   ORDER BY t.mo, t.full_name;
END;
$$;
REVOKE ALL ON FUNCTION public.marketer_period_commission(uuid, date, date) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.marketer_period_commission(uuid, date, date) TO authenticated;

CREATE OR REPLACE FUNCTION public.marketer_monthly_tier_commission(
  p_factory uuid,
  p_from date,
  p_to date
)
RETURNS TABLE(
  month date,
  sales_rep_id uuid,
  marketer text,
  code text,
  tier text,
  target numeric,
  posted numeric,
  returned numeric,
  net_posted numeric,
  remitted numeric,
  eligible_value numeric,
  achievement numeric,
  commission numeric
)
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public AS $$
BEGIN
  IF NOT (
    public.has_permission(auth.uid(), 'distribution'::module_key, 'view'::action_key)
    OR public.has_permission(auth.uid(), 'marketer-accounts'::module_key, 'view'::action_key)
    OR public.has_permission(auth.uid(), 'finance'::module_key, 'view'::action_key)
    OR public.has_permission(auth.uid(), 'payments'::module_key, 'view'::action_key)
  ) THEN
    RAISE EXCEPTION 'Insufficient permissions';
  END IF;
  IF NOT public._works_in_factory(auth.uid(), p_factory) THEN
    RAISE EXCEPTION 'Insufficient permissions';
  END IF;
  IF p_from IS NULL OR p_to IS NULL OR p_to < p_from THEN
    RAISE EXCEPTION 'Choose a valid date range';
  END IF;
  IF p_to - p_from > 366 THEN
    RAISE EXCEPTION 'Choose at most one year';
  END IF;

  RETURN QUERY
  WITH months AS (
    SELECT m.month_start::date AS month
      FROM generate_series(
        date_trunc('month', p_from)::date,
        date_trunc('month', p_to)::date,
        interval '1 month'
      ) AS m(month_start)
  ), reps AS (
    SELECT r.id, r.full_name, r.code, r.status
      FROM public.sales_reps r
     WHERE r.factory_id = p_factory AND r.kind = 'rep'
  ), posted_by_month AS (
    SELECT date_trunc('month', d.dispatch_date)::date AS month,
           d.sales_rep_id AS rep_id,
           SUM(d.total_value) AS value
      FROM public.stock_dispatches d
     WHERE d.factory_id = p_factory
       AND d.status::text <> 'reversed'
       AND d.dispatch_date >= date_trunc('month', p_from)::date
       AND d.dispatch_date < (date_trunc('month', p_to) + interval '1 month')::date
     GROUP BY 1, 2
  ), returned_by_month AS (
    SELECT date_trunc('month', rr.return_date)::date AS month,
           rr.sales_rep_id AS rep_id,
           SUM(COALESCE(ri.accepted_quantity, ri.quantity_returned) * ri.unit_price) AS value
      FROM public.rep_returns rr
      JOIN public.rep_return_items ri ON ri.rep_return_id = rr.id
     WHERE rr.factory_id = p_factory
       AND rr.status::text = 'completed'
       AND rr.return_date >= date_trunc('month', p_from)::date
       AND rr.return_date < (date_trunc('month', p_to) + interval '1 month')::date
     GROUP BY 1, 2
  ), remitted_by_month AS (
    SELECT date_trunc('month', rm.day)::date AS month,
           rm.rep AS rep_id,
           SUM(rm.amount) AS value
      FROM (
        SELECT x.sales_rep_id AS rep, x.remittance_date AS day, x.amount
          FROM public.rep_remittances x
         WHERE x.factory_id = p_factory
        UNION ALL
        SELECT v.rep, v.day, v.amount
          FROM public._marketer_recovery(
                 p_factory, date_trunc('month', p_from)::date,
                 (date_trunc('month', p_to) + interval '1 month - 1 day')::date) v
      ) rm
     WHERE rm.day >= date_trunc('month', p_from)::date
       AND rm.day < (date_trunc('month', p_to) + interval '1 month')::date
     GROUP BY 1, 2
  ), result AS (
    SELECT mo.month, r.id AS rep_id, r.full_name, r.code,
           COALESCE(p.value, 0)::numeric AS posted_value,
           COALESCE(ret.value, 0)::numeric AS returned_value,
           GREATEST(COALESCE(p.value, 0) - COALESCE(ret.value, 0), 0)::numeric AS net_posted_value,
           COALESCE(rm.value, 0)::numeric AS remitted_value
      FROM months mo
      CROSS JOIN reps r
      LEFT JOIN posted_by_month p ON p.month = mo.month AND p.rep_id = r.id
      LEFT JOIN returned_by_month ret ON ret.month = mo.month AND ret.rep_id = r.id
      LEFT JOIN remitted_by_month rm ON rm.month = mo.month AND rm.rep_id = r.id
     WHERE r.status = 'active'
        OR p.rep_id IS NOT NULL
        OR ret.rep_id IS NOT NULL
        OR rm.rep_id IS NOT NULL
  )
  SELECT result.month, result.rep_id, result.full_name::text, result.code::text,
         s.tier, s.target,
         result.posted_value, result.returned_value, result.net_posted_value,
         result.remitted_value, result.remitted_value, s.achievement, s.commission
    FROM result CROSS JOIN LATERAL public._commission_status(result.remitted_value) s
   ORDER BY result.month, result.full_name;
END;
$$;
REVOKE ALL ON FUNCTION public.marketer_monthly_tier_commission(uuid, date, date) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.marketer_monthly_tier_commission(uuid, date, date) TO authenticated;

NOTIFY pgrst, 'reload schema';
