-- ============================================================================
-- Lugbe marketers: the account reconciliation starts from the balance b/f
-- ----------------------------------------------------------------------------
-- User (2026-12-10): "let it be a balance brought forward as at the date the
-- sheet stops and subsequent postings, returns and payment should add up on
-- the bbf". The customers' credit at 30 Nov (20261203100000, corrected to the
-- November sheet by 20261210090000) is a debt with no invoice on the
-- marketer's account. The four cards (rep_sales_account) already count it.
-- The goods-based "Account reconciliation" (rep_account_summary) took it off
-- as credit outstanding but never added it, so each Lugbe marketer showed a
-- shortage of their whole b/f.
--
-- rep_account_summary now returns credit_bf (customers' credit brought
-- forward: debts with no invoice on the marketer, dated up to the end of the
-- range) and adds it, in Lugbe only:
--   goods out + credit b/f - returns - jugs + jugs owed - cash remitted
--   - credit outstanding - customer payments on rep credit
-- So the account starts at 0 on 30 Nov (the sheet's cash was all remitted).
-- From then on postings add, and returns, remittances and customers' payments
-- (the b/f's included) take off. Kubwa: unchanged (credit_bf is 0 there).
-- Otherwise as 20261110170000. Read only.
-- Paste into the Supabase SQL Editor (choose "run without RLS" if asked).
-- ============================================================================

CREATE OR REPLACE FUNCTION public.rep_account_summary(p_sales_rep_id uuid, p_from date DEFAULT NULL, p_to date DEFAULT NULL)
RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public
AS $fn$
DECLARE
  v_uid uuid := auth.uid();
  v_goods_out numeric := 0;
  v_accepted numeric := 0;
  v_written_off numeric := 0;
  v_damaged numeric := 0;
  v_rejected numeric := 0;
  v_cash numeric := 0;
  v_credit numeric := 0;
  v_collected numeric := 0;
  v_van_value numeric := 0;
  v_sales_count int := 0;
  v_sales_value numeric := 0;
  v_jugs_back numeric := 0;
  v_jugs_value numeric := 0;
  v_jugs_owed numeric := 0;
  v_jugs_owed_value numeric := 0;
  v_jugs_returned numeric := 0;
  v_bf numeric := 0;
BEGIN
  IF NOT public.has_permission(v_uid, 'distribution'::module_key, 'view'::action_key) THEN
    RAISE EXCEPTION 'Insufficient permissions';
  END IF;

  SELECT COALESCE(SUM(sdi.line_value), 0) INTO v_goods_out
  FROM stock_dispatch_items sdi
  JOIN stock_dispatches sd ON sd.id = sdi.dispatch_id
  WHERE sd.sales_rep_id = p_sales_rep_id AND sd.status = 'posted'
    AND (p_from IS NULL OR sd.dispatch_date >= p_from)
    AND (p_to   IS NULL OR sd.dispatch_date <= p_to);

  SELECT
    COALESCE(SUM(COALESCE(rri.accepted_quantity,0) * rri.unit_price), 0),
    COALESCE(SUM(CASE WHEN NOT rri.charge_rep THEN (rri.damaged_quantity + rri.rejected_quantity) * rri.unit_price ELSE 0 END), 0),
    COALESCE(SUM(rri.damaged_quantity * rri.unit_price), 0),
    COALESCE(SUM(rri.rejected_quantity * rri.unit_price), 0)
  INTO v_accepted, v_written_off, v_damaged, v_rejected
  FROM rep_return_items rri
  JOIN rep_returns rr ON rr.id = rri.rep_return_id
  WHERE rr.sales_rep_id = p_sales_rep_id AND rr.status = 'completed'
    AND (p_from IS NULL OR rr.return_date >= p_from)
    AND (p_to   IS NULL OR rr.return_date <= p_to);

  SELECT COALESCE(SUM(amount), 0) INTO v_cash
  FROM rep_remittances
  WHERE sales_rep_id = p_sales_rep_id
    AND (p_from IS NULL OR remittance_date >= p_from)
    AND (p_to   IS NULL OR remittance_date <= p_to);

  SELECT COALESCE(SUM(outstanding), 0) INTO v_credit
  FROM debts
  WHERE sales_rep_id = p_sales_rep_id AND status <> 'paid';

  v_collected := public._rep_credit_collected(p_sales_rep_id);

  -- Customers' credit brought forward (debts with no invoice on the
  -- marketer), Lugbe only: the opening position the rest adds up on.
  SELECT COALESCE(SUM(d.total_amount), 0) INTO v_bf
    FROM debts d JOIN sales_reps r ON r.id = d.sales_rep_id
    JOIN factories f ON f.id = r.factory_id AND f.code = 'lugbe'
   WHERE d.sales_rep_id = p_sales_rep_id AND d.sale_id IS NULL AND d.customer_id IS NOT NULL
     AND (p_to IS NULL OR (d.created_at AT TIME ZONE 'Africa/Lagos')::date <= p_to);

  -- Old money credits for jugs (before 2026-11-03), only where there are any.
  SELECT COALESCE(SUM(j.quantity_received), 0), COALESCE(SUM(j.quantity_received * j.credit_price), 0)
    INTO v_jugs_back, v_jugs_value
    FROM jug_returns j
   WHERE j.sales_rep_id = p_sales_rep_id AND j.status = 'verified' AND j.credit_price IS NOT NULL
     AND (p_from IS NULL OR (j.verified_at AT TIME ZONE 'Africa/Lagos')::date >= p_from)
     AND (p_to   IS NULL OR (j.verified_at AT TIME ZONE 'Africa/Lagos')::date <= p_to);

  -- Every empty jug returned, however it was entered (2026-11-10).
  SELECT COALESCE(SUM(m.quantity), 0) INTO v_jugs_returned
    FROM container_movements m
    JOIN container_types ct ON ct.id = m.container_type_id
   WHERE m.from_type = 'sales_rep' AND m.from_id = p_sales_rep_id AND m.source = 'return'
     AND ct.name ~* 'jug|dispenser'
     AND (p_from IS NULL OR public._jug_day(m.created_at) >= p_from)
     AND (p_to   IS NULL OR public._jug_day(m.created_at) <= p_to);

  -- Rule A (2026-11-03): every jug that went out with a posting and has not
  -- come back -- in an unsold dispenser or as an empty returned -- is owed at
  -- the jug's price. Old and New Dispenser Jug are one (2026-11-10).
  WITH moves AS (
    SELECT pj.container_type_id AS t, sdi.quantity * pj.per_unit AS q
      FROM stock_dispatch_items sdi
      JOIN stock_dispatches sd ON sd.id = sdi.dispatch_id
      CROSS JOIN LATERAL public._product_jug(sdi.product_id) pj
     WHERE sd.sales_rep_id = p_sales_rep_id AND sd.status = 'posted' AND sdi.jar_mode IS NULL
       AND (p_from IS NULL OR sd.dispatch_date >= p_from)
       AND (p_to   IS NULL OR sd.dispatch_date <= p_to)
    UNION ALL
    SELECT pj.container_type_id, -COALESCE(rri.accepted_quantity, 0) * pj.per_unit
      FROM rep_return_items rri
      JOIN rep_returns rr ON rr.id = rri.rep_return_id
      CROSS JOIN LATERAL public._product_jug(rri.product_id) pj
     WHERE rr.sales_rep_id = p_sales_rep_id AND rr.status = 'completed' AND rri.jar_mode IS NULL
       AND (p_from IS NULL OR rr.return_date >= p_from)
       AND (p_to   IS NULL OR rr.return_date <= p_to)
    UNION ALL
    SELECT m.container_type_id, -m.quantity
      FROM container_movements m
     WHERE m.from_type = 'sales_rep' AND m.from_id = p_sales_rep_id AND m.source = 'return'
       AND (p_from IS NULL OR public._jug_day(m.created_at) >= p_from)
       AND (p_to   IS NULL OR public._jug_day(m.created_at) <= p_to)
  ), priced AS (
    SELECT CASE WHEN ct.name ~* 'jug|dispenser' THEN 'jug' ELSE ct.id::text END AS g,
           moves.q, COALESCE(e.unit_price, ct.jar_price, 0) AS price
      FROM moves
      JOIN container_types ct ON ct.id = moves.t
      LEFT JOIN LATERAL public._jug_empty_product(ct.id, ct.factory_id) e ON true
  ), per AS (
    SELECT g, GREATEST(SUM(q), 0) AS owed, MAX(price) AS price FROM priced GROUP BY g
  )
  SELECT COALESCE(SUM(owed), 0), COALESCE(SUM(owed * price), 0)
    INTO v_jugs_owed, v_jugs_owed_value
    FROM per;

  SELECT COALESCE(SUM(rs.quantity * p.unit_price), 0) INTO v_van_value
  FROM rep_stock rs JOIN products p ON p.id = rs.product_id
  WHERE rs.sales_rep_id = p_sales_rep_id;

  SELECT COUNT(*), COALESCE(SUM(grand_total), 0) INTO v_sales_count, v_sales_value
  FROM sales
  WHERE sales_rep_id = p_sales_rep_id
    AND status = 'posted' AND deleted_at IS NULL AND NOT COALESCE(is_pr, false)
    AND (p_from IS NULL OR sale_date >= p_from)
    AND (p_to   IS NULL OR sale_date <= p_to);

  RETURN jsonb_build_object(
    'goods_out_value', v_goods_out,
    'accepted_returns_value', v_accepted + v_written_off,
    'accepted_only_value', v_accepted,
    'written_off_value', v_written_off,
    'damaged_value', v_damaged,
    'rejected_value', v_rejected,
    'cash_remitted', v_cash,
    'credit_outstanding', v_credit,
    'credit_collected', v_collected,
    'van_stock_value', v_van_value,
    'sales_count', v_sales_count,
    'sales_value', v_sales_value,
    'empty_jugs_returned', v_jugs_back,
    'empty_jugs_value', v_jugs_value,
    'jugs_returned', v_jugs_returned,
    'jugs_owed', v_jugs_owed,
    'jugs_owed_value', v_jugs_owed_value,
    'credit_bf', v_bf,
    'net_balance_owed', v_goods_out + v_bf - (v_accepted + v_written_off) - v_jugs_value + v_jugs_owed_value
                        - v_cash - v_credit - v_collected
  );
END;
$fn$;
REVOKE ALL ON FUNCTION public.rep_account_summary(uuid, date, date) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.rep_account_summary(uuid, date, date) TO authenticated;

NOTIFY pgrst, 'reload schema';
