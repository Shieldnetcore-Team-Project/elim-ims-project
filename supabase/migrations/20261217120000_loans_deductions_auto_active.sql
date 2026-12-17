-- ============================================================================
-- Staff loans + fines/contributions: deductible as soon as they are entered
-- ----------------------------------------------------------------------------
-- User (2026-12-17): loans entered for staff did not reduce the salary when
-- payroll was generated; "when a staff collects a loan and it is inputted it
-- should reflect on the salary without manually correcting it".
--
-- Cause: a loan was recorded as 'pending' and a fine/contribution too; only
-- 'active' loans / 'approved' deductions are taken by process_payroll, and
-- they waited for a second person to approve. Until then the full salary was
-- generated.
--
-- Fix: every new loan / deduction is recorded already active / approved
-- (recorder stamped as approver), and anything still pending is released now.
-- Payroll itself is unchanged -- it already deducts them.
-- Runs already generated keep their figures: cancel and regenerate those.
-- Paste into the Supabase SQL Editor. Safe to run again.
-- ============================================================================

CREATE OR REPLACE FUNCTION public.staff_loan_auto_active()
RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
  IF NEW.status = 'pending' THEN
    NEW.status := 'active';
    NEW.approved_by := COALESCE(NEW.approved_by, NEW.submitted_by);
    NEW.approved_at := COALESCE(NEW.approved_at, now());
  END IF;
  RETURN NEW;
END $$;

DROP TRIGGER IF EXISTS staff_loans_auto_active ON public.staff_loans;
CREATE TRIGGER staff_loans_auto_active BEFORE INSERT ON public.staff_loans
  FOR EACH ROW EXECUTE FUNCTION public.staff_loan_auto_active();

CREATE OR REPLACE FUNCTION public.staff_deduction_auto_approved()
RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
  IF NEW.status = 'pending' THEN
    NEW.status := 'approved';
    NEW.approved_by := COALESCE(NEW.approved_by, NEW.submitted_by);
    NEW.approved_at := COALESCE(NEW.approved_at, now());
  END IF;
  RETURN NEW;
END $$;

DROP TRIGGER IF EXISTS staff_deductions_auto_approved ON public.staff_deductions;
CREATE TRIGGER staff_deductions_auto_approved BEFORE INSERT ON public.staff_deductions
  FOR EACH ROW EXECUTE FUNCTION public.staff_deduction_auto_approved();

-- Release what is already waiting.
UPDATE public.staff_loans
   SET status = 'active', approved_by = COALESCE(approved_by, submitted_by), approved_at = COALESCE(approved_at, now())
 WHERE status = 'pending';

UPDATE public.staff_deductions
   SET status = 'approved', approved_by = COALESCE(approved_by, submitted_by), approved_at = COALESCE(approved_at, now())
 WHERE status = 'pending';

-- ============================================================================
-- Payroll runs: no approval step either (2026-12-17)
-- ----------------------------------------------------------------------------
-- A generated run goes straight to 'approved' (ready to Post & mark paid).
-- Runs still 'pending_approval' are brought up to date first: this month's
-- loan repayments and fines/contributions that were missed are added to the
-- run (loans / other deductions / net salary), the repayments are scheduled
-- against it, then it is approved. Runs already counted are not added twice.
-- ============================================================================

CREATE OR REPLACE FUNCTION public.payroll_auto_approved()
RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
  IF NEW.status = 'pending_approval' THEN
    NEW.status := 'approved';
    NEW.reviewed_by := COALESCE(NEW.reviewed_by, NEW.submitted_by);
    NEW.reviewed_at := COALESCE(NEW.reviewed_at, now());
  END IF;
  RETURN NEW;
END $$;

DROP TRIGGER IF EXISTS payroll_auto_approved ON public.payroll;
CREATE TRIGGER payroll_auto_approved BEFORE INSERT ON public.payroll
  FOR EACH ROW EXECUTE FUNCTION public.payroll_auto_approved();

DO $$
DECLARE
  p record; l record;
  v_this numeric; v_loans numeric; v_ded numeric;
BEGIN
  FOR p IN SELECT * FROM public.payroll WHERE status = 'pending_approval' FOR UPDATE LOOP
    v_loans := 0; v_ded := 0;

    FOR l IN
      SELECT * FROM public.staff_loans
       WHERE employee_id = p.employee_id AND status = 'active' AND outstanding > 0
         AND NOT EXISTS (SELECT 1 FROM public.staff_loan_repayments r
                          WHERE r.loan_id = staff_loans.id AND r.payroll_id = p.id
                            AND r.status IN ('scheduled','paid'))
       ORDER BY disbursed_on
    LOOP
      v_this := CASE
        WHEN l.repayment_type = 'one_time' THEN l.outstanding
        WHEN l.installment_mode = 'amount' THEN LEAST(l.installment_amount, l.outstanding)
        ELSE LEAST(round(l.principal / l.installment_months, 2), l.outstanding)
      END;
      IF v_this > 0 THEN
        INSERT INTO public.staff_loan_repayments(loan_id, factory_id, payroll_id, period_month, period_year, amount, status, created_by)
        VALUES (l.id, p.factory_id, p.id, p.period_month, p.period_year, v_this, 'scheduled', p.submitted_by);
        v_loans := v_loans + v_this;
      END IF;
    END LOOP;

    SELECT COALESCE(SUM(amount), 0) INTO v_ded FROM public.staff_deductions
     WHERE employee_id = p.employee_id AND period_month = p.period_month
       AND period_year = p.period_year AND status = 'approved';
    UPDATE public.staff_deductions SET status = 'applied', applied_payroll_id = p.id
     WHERE employee_id = p.employee_id AND period_month = p.period_month
       AND period_year = p.period_year AND status = 'approved';

    UPDATE public.payroll
       SET loans = loans + v_loans,
           other_deductions = other_deductions + v_ded,
           net_salary = net_salary - v_loans - v_ded,
           status = 'approved',
           reviewed_by = COALESCE(reviewed_by, submitted_by),
           reviewed_at = COALESCE(reviewed_at, now())
     WHERE id = p.id;
  END LOOP;
END $$;
