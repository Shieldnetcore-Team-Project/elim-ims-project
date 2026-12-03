-- ============================================================================
-- Marketer account cards worked out from the sales booked (3 Dec 2026)
-- ----------------------------------------------------------------------------
-- User (2026-12-03), on a marketer's account (Sales booked 22 . 1,173,350 /
-- Cash remitted 860,950 / Credit outstanding 332,300 / Balance owed by rep
-- 140,500): "these cards figures is not accurate ... for all marketers, the
-- sales booked, cash remitted, credit outstanding and balance owed by reps.
-- work on it to be accurate from the sales booked ... on both kubwa and lugbe".
-- The old balance came from goods out less returns, then took off cash
-- remitted AND the customer payments again (money a marketer collects is what
-- they remit), and credit outstanding ignored the dates.
--
-- rep_sales_account(rep, from, to) -- one marketer, both factories:
--   sales_booked        posted sales on the marketer's account in the dates
--   credit_on_sales     what customers still owe on those sales
--   credit_bf / credit_bf_outstanding
--                       customer credit brought forward (debts with no sale,
--                       e.g. the opening balances) dated in the range, and
--                       what is still owed on it
--   paid_by_customers   (sales_booked - credit_on_sales)
--                       + (credit_bf - credit_bf_outstanding)
--   credit_outstanding  credit_on_sales + credit_bf_outstanding
--   cash_remitted       remittances recorded in the dates
--   balance_owed        paid_by_customers - cash_remitted
--                       = sales_booked + credit_bf - credit_outstanding - cash_remitted
--                       (below 0 = the marketer has handed in more)
-- No dates = everything so far. Read only. Idempotent.
-- ============================================================================

CREATE OR REPLACE FUNCTION public.rep_sales_account(p_rep uuid, p_from date DEFAULT NULL, p_to date DEFAULT NULL)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public AS $$
DECLARE
  v_uid uuid := auth.uid();
  v_count int; v_booked numeric; v_on_sales numeric;
  v_bf numeric; v_bf_out numeric; v_cash numeric;
BEGIN
  IF NOT (public.has_permission(v_uid, 'distribution'::module_key, 'view'::action_key)
          OR public.has_permission(v_uid, 'marketer-accounts'::module_key, 'view'::action_key)
          OR public.has_permission(v_uid, 'finance'::module_key, 'view'::action_key)
          OR public.has_permission(v_uid, 'payments'::module_key, 'view'::action_key)) THEN
    RAISE EXCEPTION 'Insufficient permissions';
  END IF;

  WITH s AS (
    SELECT x.id, x.grand_total FROM sales x
     WHERE (x.account_rep_id = p_rep OR x.sales_rep_id = p_rep)
       AND x.status = 'posted' AND x.deleted_at IS NULL AND NOT COALESCE(x.is_pr, false)
       AND (p_from IS NULL OR x.sale_date >= p_from)
       AND (p_to   IS NULL OR x.sale_date <= p_to)
  )
  SELECT COUNT(*), COALESCE(SUM(s.grand_total), 0),
         COALESCE((SELECT SUM(d.outstanding) FROM debts d
                    WHERE d.sale_id IN (SELECT id FROM s) AND d.status <> 'paid'), 0)
    INTO v_count, v_booked, v_on_sales
    FROM s;

  SELECT COALESCE(SUM(d.total_amount), 0),
         COALESCE(SUM(CASE WHEN d.status <> 'paid' THEN d.outstanding ELSE 0 END), 0)
    INTO v_bf, v_bf_out
    FROM debts d
   WHERE d.sale_id IS NULL AND (d.account_rep_id = p_rep OR d.sales_rep_id = p_rep)
     AND (p_from IS NULL OR (d.created_at AT TIME ZONE 'Africa/Lagos')::date >= p_from)
     AND (p_to   IS NULL OR (d.created_at AT TIME ZONE 'Africa/Lagos')::date <= p_to);

  SELECT COALESCE(SUM(m.amount), 0) INTO v_cash
    FROM rep_remittances m
   WHERE m.sales_rep_id = p_rep
     AND (p_from IS NULL OR m.remittance_date >= p_from)
     AND (p_to   IS NULL OR m.remittance_date <= p_to);

  RETURN jsonb_build_object(
    'sales_count', v_count,
    'sales_booked', v_booked,
    'credit_on_sales', v_on_sales,
    'credit_bf', v_bf,
    'credit_bf_outstanding', v_bf_out,
    'paid_by_customers', (v_booked - v_on_sales) + (v_bf - v_bf_out),
    'credit_outstanding', v_on_sales + v_bf_out,
    'cash_remitted', v_cash,
    'balance_owed', (v_booked - v_on_sales) + (v_bf - v_bf_out) - v_cash
  );
END;
$$;
REVOKE ALL ON FUNCTION public.rep_sales_account(uuid, date, date) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.rep_sales_account(uuid, date, date) TO authenticated;

NOTIFY pgrst, 'reload schema';
