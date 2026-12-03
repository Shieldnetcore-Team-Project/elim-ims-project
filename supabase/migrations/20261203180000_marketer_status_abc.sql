-- ============================================================================
-- Marketer statuses A, B and C (3 Dec 2026)
-- ----------------------------------------------------------------------------
-- User (2026-12-03): "create where we can add each marketer can have status
-- A, Status B ... in the marketers page" -- then: "Status A (22,000,000
-- target, N200,000 commission), Status B (11,000,000 target, N100,000
-- commission) and then Status C (5,500,000, commission 45,000) for both
-- factories, Kubwa and Lugbe".
--   * sales_reps.commission_tier takes A, B or C;
--   * the monthly targets / commissions live in one place:
--       _commission_tier_target(tier)   A 22,000,000  B 11,000,000  C 5,500,000
--       _commission_tier_amount(tier)   A    200,000  B    100,000  C    45,000
--     (Status B commission was 90,000);
--   * marketer_monthly_tier_commission and marketer_period_commission use
--     them (a marketer with no status is still measured against 22,000,000
--     on Commission on remittances, and earns no tier commission);
--   * set_marketer_commission_tier(rep, tier): Distribution edit, or the
--     Accounts rights that set commission rates (payments / debts write,
--     distribution approve, finance post). Audited.
-- Both factories. Idempotent.
-- ============================================================================

-- The A/B rule was added unnamed (Postgres called it sales_reps_check):
-- drop whichever check on sales_reps limits commission_tier.
DO $$
DECLARE c record;
BEGIN
  FOR c IN SELECT conname FROM pg_constraint
            WHERE conrelid = 'public.sales_reps'::regclass AND contype = 'c'
              AND pg_get_constraintdef(oid) ILIKE '%commission_tier%' LOOP
    EXECUTE format('ALTER TABLE public.sales_reps DROP CONSTRAINT %I', c.conname);
  END LOOP;
END $$;
ALTER TABLE public.sales_reps ADD CONSTRAINT sales_reps_commission_tier_check
  CHECK (commission_tier IS NULL OR (kind = 'rep' AND commission_tier IN ('A', 'B', 'C')));

CREATE OR REPLACE FUNCTION public._commission_tier_target(p_tier text)
RETURNS numeric LANGUAGE sql IMMUTABLE AS $$
  SELECT CASE p_tier WHEN 'A' THEN 22000000::numeric WHEN 'B' THEN 11000000::numeric
                     WHEN 'C' THEN 5500000::numeric ELSE 0::numeric END;
$$;
CREATE OR REPLACE FUNCTION public._commission_tier_amount(p_tier text)
RETURNS numeric LANGUAGE sql IMMUTABLE AS $$
  SELECT CASE p_tier WHEN 'A' THEN 200000::numeric WHEN 'B' THEN 100000::numeric
                     WHEN 'C' THEN 45000::numeric ELSE 0::numeric END;
$$;

CREATE OR REPLACE FUNCTION public.set_marketer_commission_tier(p_rep uuid, p_tier text)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE v_uid uuid := auth.uid(); v_rep sales_reps%ROWTYPE; v_tier text := NULLIF(upper(btrim(p_tier)), '');
BEGIN
  IF NOT (public.has_permission(v_uid, 'distribution'::module_key, 'edit'::action_key)
          OR public.has_permission(v_uid, 'distribution'::module_key, 'approve'::action_key)
          OR public.has_permission(v_uid, 'payments'::module_key, 'write'::action_key)
          OR public.has_permission(v_uid, 'debts'::module_key, 'write'::action_key)
          OR public.has_permission(v_uid, 'finance'::module_key, 'post'::action_key)) THEN
    RAISE EXCEPTION 'Insufficient permissions';
  END IF;
  SELECT * INTO v_rep FROM sales_reps WHERE id = p_rep FOR UPDATE;
  IF NOT FOUND OR v_rep.kind <> 'rep' THEN RAISE EXCEPTION 'Marketer not found'; END IF;
  IF NOT public._works_in_factory(v_uid, v_rep.factory_id) THEN RAISE EXCEPTION 'Insufficient permissions'; END IF;
  IF v_tier IS NULL OR v_tier NOT IN ('A', 'B', 'C') THEN RAISE EXCEPTION 'Choose Status A, B or C'; END IF;
  UPDATE sales_reps SET commission_tier = v_tier WHERE id = p_rep;
  INSERT INTO audit_logs(user_id, factory_id, action, entity, entity_id, old_value, new_value)
  VALUES (v_uid, v_rep.factory_id, 'set_commission_tier', 'sales_reps', p_rep::text,
          jsonb_build_object('commission_tier', v_rep.commission_tier),
          jsonb_build_object('commission_tier', v_tier, 'who', v_rep.full_name));
  RETURN jsonb_build_object('tier', v_tier);
END;
$$;
REVOKE ALL ON FUNCTION public.set_marketer_commission_tier(uuid, text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.set_marketer_commission_tier(uuid, text) TO authenticated;

-- Monthly tier commission (20261105240000), targets and commissions from the helpers.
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
    SELECT r.id, r.full_name, r.code, r.status, r.commission_tier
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
    SELECT date_trunc('month', rm.remittance_date)::date AS month,
           rm.sales_rep_id AS rep_id,
           SUM(rm.amount) AS value
      FROM public.rep_remittances rm
     WHERE rm.factory_id = p_factory
       AND rm.remittance_date >= date_trunc('month', p_from)::date
       AND rm.remittance_date < (date_trunc('month', p_to) + interval '1 month')::date
     GROUP BY 1, 2
  ), result AS (
    SELECT mo.month, r.id AS rep_id, r.full_name, r.code, r.commission_tier,
           public._commission_tier_target(r.commission_tier) AS target_value,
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
         result.commission_tier::text, result.target_value,
         result.posted_value, result.returned_value, result.net_posted_value,
         result.remitted_value,
         LEAST(result.net_posted_value, result.remitted_value),
         CASE WHEN result.target_value > 0
              THEN ROUND(LEAST(result.net_posted_value, result.remitted_value) / result.target_value * 100, 2)
              ELSE NULL END,
         CASE WHEN result.target_value > 0
                    AND LEAST(result.net_posted_value, result.remitted_value) >= result.target_value
              THEN public._commission_tier_amount(result.commission_tier)
              ELSE 0::numeric END
    FROM result
   ORDER BY result.month, result.full_name;
END;
$$;
REVOKE ALL ON FUNCTION public.marketer_monthly_tier_commission(uuid, date, date) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.marketer_monthly_tier_commission(uuid, date, date) TO authenticated;

-- Commission on remittances (20261203140000): Status C target 5,500,000 too.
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
           COALESCE(NULLIF(public._commission_tier_target(r.commission_tier), 0), 22000000::numeric) AS target,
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
