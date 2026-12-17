-- ============================================================================
-- Odunayo Akinyele (Lugbe Factory only): remove the CANCELLED 50,000 loan
-- (LN-20261216-55137). The ACTIVE 50,000 loan (LN-20261217-93351) is left
-- alone -- it is his remaining 50,000 for the December salary.
-- Paste into the Supabase SQL Editor.
-- ============================================================================

DO $$
DECLARE
  v_lugbe uuid := (SELECT id FROM public.factories WHERE code = 'lugbe');
  v_loan public.staff_loans%ROWTYPE;
BEGIN
  SELECT l.* INTO v_loan
    FROM public.staff_loans l
    JOIN public.employees e ON e.id = l.employee_id
   WHERE l.loan_number = 'LN-20261216-55137'
     AND l.status = 'cancelled'
     AND l.principal = 50000
     AND e.factory_id = v_lugbe
     AND e.full_name ILIKE '%odunayo%akinyele%';
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Cancelled loan LN-20261216-55137 for Odunayo (Lugbe) not found -- nothing deleted';
  END IF;
  IF EXISTS (SELECT 1 FROM public.staff_loan_repayments WHERE loan_id = v_loan.id AND status = 'paid') THEN
    RAISE EXCEPTION 'That loan has paid repayments -- not deleted';
  END IF;

  DELETE FROM public.staff_loan_repayments WHERE loan_id = v_loan.id;
  DELETE FROM public.staff_loans WHERE id = v_loan.id;

  INSERT INTO public.audit_logs(user_id, factory_id, action, entity, entity_id, old_value)
  VALUES (auth.uid(), v_loan.factory_id, 'delete_cancelled_loan', 'staff_loans', v_loan.id::text,
          jsonb_build_object('loan_number', v_loan.loan_number, 'principal', v_loan.principal));
  RAISE NOTICE 'Deleted cancelled loan %', v_loan.loan_number;
END $$;

-- Check: only the active 50,000 loan is left.
SELECT l.loan_number, l.principal, l.status
FROM public.staff_loans l JOIN public.employees e ON e.id = l.employee_id
WHERE e.full_name ILIKE '%odunayo%akinyele%'
  AND e.factory_id = (SELECT id FROM public.factories WHERE code = 'lugbe');
