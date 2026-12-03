-- ============================================================================
-- Kubwa Accounts see Account/Finance › Maintenance (3 Dec 2026)
-- ----------------------------------------------------------------------------
-- User (2026-12-03), after Account/Finance › Maintenance worked in Lugbe:
-- "implement this also in the kubwa factory for maintenance so that account
-- can access all postings from maintenance".
-- The tab, the maintenance reads and the accept/reject of requests and
-- expenses go by is_requisition_accounts: the accountant role, Admin, or
-- Finance 'approve' granted on the account. Kubwa's Accounts (Marry) has the
-- Accountant page by rights on her own account (finance view/create/edit/
-- post ..., 20261102230000), not the accountant role, so she was left out.
-- Now Finance 'post' granted on the account counts as Accounts too -- the
-- right that lets Accounts post on the Accountant page.
-- Applies to every factory (Lugbe's accountants already count). Idempotent.
-- ============================================================================

CREATE OR REPLACE FUNCTION public.is_requisition_accounts(p_uid uuid)
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
  SELECT p_uid IS NOT NULL AND (
    public.has_role(p_uid, 'accountant')
    OR public.has_role(p_uid, 'super_admin')
    OR EXISTS (SELECT 1 FROM permission_overrides
                WHERE user_id = p_uid AND module = 'finance'::module_key
                  AND action IN ('approve'::action_key, 'post'::action_key) AND granted)
  );
$$;
GRANT EXECUTE ON FUNCTION public.is_requisition_accounts(uuid) TO authenticated;

NOTIFY pgrst, 'reload schema';
