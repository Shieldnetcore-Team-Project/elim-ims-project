-- ============================================================================
-- Odunayo Akinyele (Lugbe Factory only): the 50,000 loan was entered twice -- remove one.
-- Keeps the OLDER 50,000 loan (it stays his remaining 50,000, taken off the
-- December salary); deletes the NEWER duplicate. If the duplicate was already
-- counted on a December run that is not yet paid, that run is corrected too.
-- Paste into the Supabase SQL Editor. Run it BEFORE or AFTER the
-- loans_deductions_auto_active migration -- either order is fine.
-- ============================================================================

-- 1. Look first: his loans (run this alone if you want to check).
SELECT l.loan_number, l.principal, l.amount_repaid, l.status, l.created_at
FROM public.staff_loans l
JOIN public.employees e ON e.id = l.employee_id
WHERE e.full_name ILIKE '%odunayo%akinyele%' AND e.factory_id = (SELECT id FROM public.factories WHERE code = 'lugbe')
ORDER BY l.created_at;

-- 2. Remove the newer 50,000 duplicate.
DO $$
DECLARE
  v_emp uuid;
  v_dup public.staff_loans%ROWTYPE;
  v_n int;
  r record;
BEGIN
  SELECT id INTO v_emp FROM public.employees WHERE full_name ILIKE '%odunayo%akinyele%' AND factory_id = (SELECT id FROM public.factories WHERE code = 'lugbe') LIMIT 1;
  IF v_emp IS NULL THEN RAISE EXCEPTION 'Odunayo Akinyele not found in Lugbe Factory'; END IF;

  SELECT count(*) INTO v_n FROM public.staff_loans
   WHERE employee_id = v_emp AND principal = 50000 AND status IN ('pending','active');
  IF v_n < 2 THEN
    RAISE EXCEPTION 'Expected two 50,000 loans for Odunayo, found % -- nothing deleted', v_n;
  END IF;

  SELECT * INTO v_dup FROM public.staff_loans
   WHERE employee_id = v_emp AND principal = 50000 AND status IN ('pending','active')
   ORDER BY created_at DESC LIMIT 1;

  IF EXISTS (SELECT 1 FROM public.staff_loan_repayments WHERE loan_id = v_dup.id AND status = 'paid') THEN
    RAISE EXCEPTION 'The duplicate loan % already has a paid repayment -- not deleted', v_dup.loan_number;
  END IF;

  -- take its scheduled repayment back off any unpaid payroll run
  FOR r IN SELECT * FROM public.staff_loan_repayments WHERE loan_id = v_dup.id AND status = 'scheduled' LOOP
    UPDATE public.payroll
       SET loans = GREATEST(loans - r.amount, 0), net_salary = net_salary + r.amount
     WHERE id = r.payroll_id AND status IN ('pending_approval','approved');
  END LOOP;

  DELETE FROM public.staff_loan_repayments WHERE loan_id = v_dup.id;  -- scheduled/void only
  DELETE FROM public.staff_loans WHERE id = v_dup.id;

  INSERT INTO public.audit_logs(user_id, factory_id, action, entity, entity_id, old_value)
  VALUES (auth.uid(), v_dup.factory_id, 'delete_duplicate_loan', 'staff_loans', v_dup.id::text,
          jsonb_build_object('loan_number', v_dup.loan_number, 'principal', v_dup.principal));
  RAISE NOTICE 'Deleted duplicate loan %', v_dup.loan_number;
END $$;

-- 3. Check: one 50,000 loan left, and his December run.
SELECT l.loan_number, l.principal, l.status FROM public.staff_loans l
JOIN public.employees e ON e.id = l.employee_id WHERE e.full_name ILIKE '%odunayo%akinyele%' AND e.factory_id = (SELECT id FROM public.factories WHERE code = 'lugbe');
SELECT p.status, p.gross_salary, p.loans, p.other_deductions, p.net_salary
FROM public.payroll p JOIN public.employees e ON e.id = p.employee_id
WHERE e.full_name ILIKE '%odunayo%akinyele%' AND e.factory_id = (SELECT id FROM public.factories WHERE code = 'lugbe') AND p.period_month = 12 AND p.period_year = 2026
ORDER BY p.created_at DESC;
