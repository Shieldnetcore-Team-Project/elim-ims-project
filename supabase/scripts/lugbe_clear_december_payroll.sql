-- ============================================================================
-- Lugbe Factory: clear the December 2026 payroll list so it can be generated
-- again from scratch (with the loans / deductions now counted).
-- Removes every Lugbe December 2026 run (approved or cancelled), their
-- scheduled loan repayments, and gives fines/contributions that were applied
-- to them back to 'approved' so the new runs pick them up. Loans stay active
-- with their full balance. Refuses to run if any of those runs is already
-- posted (paid) -- reverse that one first. Kubwa and Jos are untouched.
-- Paste into the Supabase SQL Editor.
-- ============================================================================

DO $$
DECLARE
  v_lugbe uuid := (SELECT id FROM public.factories WHERE code = 'lugbe');
  v_ids uuid[];
  v_n int;
BEGIN
  IF v_lugbe IS NULL THEN RAISE EXCEPTION 'No Lugbe Factory'; END IF;

  SELECT array_agg(id) INTO v_ids FROM public.payroll
   WHERE factory_id = v_lugbe AND period_month = 12 AND period_year = 2026;
  IF v_ids IS NULL THEN RAISE NOTICE 'No December 2026 runs in Lugbe'; RETURN; END IF;

  IF EXISTS (SELECT 1 FROM public.payroll WHERE id = ANY(v_ids) AND status IN ('posted','paid')) THEN
    RAISE EXCEPTION 'A December run is already posted (paid) -- reverse it first. Nothing deleted.';
  END IF;
  IF EXISTS (SELECT 1 FROM public.staff_loan_repayments WHERE payroll_id = ANY(v_ids) AND status = 'paid') THEN
    RAISE EXCEPTION 'A loan repayment on these runs is already paid. Nothing deleted.';
  END IF;

  DELETE FROM public.staff_loan_repayments WHERE payroll_id = ANY(v_ids);
  UPDATE public.staff_deductions SET status = 'approved', applied_payroll_id = NULL
   WHERE applied_payroll_id = ANY(v_ids) AND status = 'applied';
  DELETE FROM public.payroll WHERE id = ANY(v_ids);
  GET DIAGNOSTICS v_n = ROW_COUNT;

  INSERT INTO public.audit_logs(user_id, factory_id, action, entity, entity_id, new_value)
  VALUES (auth.uid(), v_lugbe, 'clear_payroll', 'payroll', 'LUGBE-2026-12',
          jsonb_build_object('runs_deleted', v_n));
  RAISE NOTICE 'Deleted % December 2026 payroll runs in Lugbe', v_n;
END $$;

-- Check: nothing left for December 2026 in Lugbe.
SELECT count(*) AS december_runs_left FROM public.payroll
WHERE factory_id = (SELECT id FROM public.factories WHERE code = 'lugbe')
  AND period_month = 12 AND period_year = 2026;
