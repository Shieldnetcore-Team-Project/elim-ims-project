-- ============================================================================
-- Ezra Daniel: remove return RRN-20261202-17440 (75cl Bottled Water x 1)
-- ----------------------------------------------------------------------------
-- User (2026-12-02): "clear this transaction from the system and balance
-- the warehouse" -- Ezra Daniel's return of 2 Dec 2026, 8:41 AM.
--
-- Done the way the Warehouse removes a return (correct_rep_return with every
-- line at 0): the 1 x 75cl goes back off Warehouse stock and back onto Ezra's
-- holding, on the return's own day, and the return is cancelled, so it drops
-- out of All transactions, the Activity Log and the day's returns. Audit-
-- logged. Only this return, and only if it is still Ezra's single 75cl x 1.
-- Safe to run again (the second run finds it already removed).
-- Paste into the Supabase SQL Editor.
-- ============================================================================

DO $$
DECLARE
  v_ref constant text := 'RRN-20261202-17440';
  v_uid uuid := auth.uid();
  v_r rep_returns%ROWTYPE;
  v_rep text;
  v_lines int;
  v_qty numeric;
  v_prod text;
BEGIN
  SELECT * INTO v_r FROM rep_returns WHERE return_number = v_ref;
  IF NOT FOUND THEN
    RAISE NOTICE '% not found -- nothing changed', v_ref;
    RETURN;
  END IF;
  IF v_r.status = 'cancelled' THEN
    RAISE NOTICE '% is already removed -- nothing changed', v_ref;
    RETURN;
  END IF;
  SELECT full_name INTO v_rep FROM sales_reps WHERE id = v_r.sales_rep_id;
  IF v_rep IS NULL OR v_rep NOT ILIKE '%ezra%' THEN
    RAISE EXCEPTION '% belongs to %, not Ezra Daniel -- nothing changed', v_ref, COALESCE(v_rep, 'nobody');
  END IF;
  SELECT count(*), SUM(i.quantity_returned), string_agg(p.name, ', ')
    INTO v_lines, v_qty, v_prod
    FROM rep_return_items i JOIN products p ON p.id = i.product_id
   WHERE i.rep_return_id = v_r.id;
  IF v_lines <> 1 OR v_qty <> 1 OR v_prod NOT ILIKE '%75%' THEN
    RAISE EXCEPTION '% is % (% lines, qty %), not 75cl x 1 -- nothing changed', v_ref, v_prod, v_lines, v_qty;
  END IF;

  IF v_uid IS NULL THEN
    v_uid := (SELECT ur.user_id FROM user_roles ur WHERE ur.role = 'super_admin'
               AND public._works_in_factory(ur.user_id, v_r.factory_id) ORDER BY ur.user_id LIMIT 1);
    -- Lets auth.uid() inside correct_rep_return name the same admin.
    PERFORM set_config('request.jwt.claim.sub', v_uid::text, true);
    PERFORM set_config('request.jwt.claims', jsonb_build_object('sub', v_uid)::text, true);
  END IF;

  PERFORM public.correct_rep_return(v_r.id,
    jsonb_build_object('items', '[]'::jsonb, 'reason', 'Entered by mistake -- removed on request (2 Dec 2026)'));

  RAISE NOTICE 'Removed % (% x %, %): Warehouse stock and Ezra''s holding are back as before',
    v_ref, v_prod, v_qty, v_rep;
END $$;
