-- ============================================================================
-- Account/Finance sees everything Maintenance records (3 Dec 2026)
-- ----------------------------------------------------------------------------
-- User (2026-12-03): a request from the maintenance officer could not be
-- found under Account/Finance; "make all logs from maintenance officer, his
-- maintenance log, request, vehicles logs, expenses and vehicle expenses to
-- be seen by the finance department to process".
-- Account/Finance › Maintenance now lists Requests (cash requisitions, Accounts
-- accept/reject), Expenses review, Vehicle expenses, Maintenance log and
-- Vehicles. Requests, request items, expenses (incl. vehicle expenses) and
-- vehicles are already readable by Accounts (is_requisition_accounts); this
-- adds the maintenance log and what it shows (parts used, stock movements,
-- part issues, purchases). Read only -- writing stays with Maintenance.
-- Idempotent.
-- ============================================================================

DROP POLICY IF EXISTS "accounts read maintenance logs" ON public.maintenance_logs;
CREATE POLICY "accounts read maintenance logs" ON public.maintenance_logs FOR SELECT TO authenticated
  USING (public.is_requisition_accounts(auth.uid()));

DROP POLICY IF EXISTS "accounts read maintenance parts" ON public.maintenance_parts;
CREATE POLICY "accounts read maintenance parts" ON public.maintenance_parts FOR SELECT TO authenticated
  USING (public.is_requisition_accounts(auth.uid()));

DROP POLICY IF EXISTS "accounts read maintenance stock movements" ON public.maintenance_stock_movements;
CREATE POLICY "accounts read maintenance stock movements" ON public.maintenance_stock_movements FOR SELECT TO authenticated
  USING (public.is_requisition_accounts(auth.uid()));

DROP POLICY IF EXISTS "accounts read maintenance issue requests" ON public.maintenance_issue_requests;
CREATE POLICY "accounts read maintenance issue requests" ON public.maintenance_issue_requests FOR SELECT TO authenticated
  USING (public.is_requisition_accounts(auth.uid()));

DROP POLICY IF EXISTS "accounts read maintenance purchases" ON public.maintenance_purchases;
CREATE POLICY "accounts read maintenance purchases" ON public.maintenance_purchases FOR SELECT TO authenticated
  USING (public.is_requisition_accounts(auth.uid()));

NOTIFY pgrst, 'reload schema';
