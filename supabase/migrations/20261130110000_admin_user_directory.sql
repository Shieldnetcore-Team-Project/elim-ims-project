-- ============================================================================
-- Admin Panel › Users: show each account's role and department
-- ----------------------------------------------------------------------------
-- User (2026-11-30): the Users list showed "No role" and "Not set" for
-- accounts that registered with a role and department. Cause: user_roles has
-- only the "read own roles" policy, so the Admin Panel could not read anyone
-- else's role. Rather than open the table, this function returns what the
-- list needs:
--   * roles: the account's user_roles rows;
--   * role_requested / department: the profile's, else what the person
--     entered when registering (auth.users metadata).
-- Who may call it: Chairman/Admin, or anyone with the Users or Pending tab
-- (any users / account-approvals permission). Users are kept per factory
-- (20261130100000): anyone but the Chairman/Admin gets only accounts whose
-- home factory they may open. Read-only. Safe to run again.
-- ============================================================================

CREATE OR REPLACE FUNCTION public.admin_user_directory()
RETURNS TABLE (
  user_id uuid,
  roles jsonb,
  role_requested text,
  department text
)
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public AS $$
#variable_conflict use_column
DECLARE
  v_uid uuid := auth.uid();
  v_kubwa uuid := (SELECT id FROM factories WHERE code = 'water');
BEGIN
  IF NOT (public.is_factory_switcher(v_uid)
          OR public.has_permission(v_uid, 'users'::module_key, 'read'::action_key)
          OR public.has_permission(v_uid, 'account-approvals'::module_key, 'read'::action_key)) THEN
    RAISE EXCEPTION 'Insufficient permissions' USING ERRCODE = '42501';
  END IF;
  RETURN QUERY
  SELECT p.id,
         COALESCE((SELECT jsonb_agg(jsonb_build_object('role', ur.role, 'factory_id', ur.factory_id))
                     FROM user_roles ur WHERE ur.user_id = p.id), '[]'::jsonb),
         COALESCE(NULLIF(trim(p.role_requested), ''), NULLIF(trim(u.raw_user_meta_data->>'role_requested'), '')),
         COALESCE(NULLIF(trim(p.department), ''), NULLIF(trim(u.raw_user_meta_data->>'department'), ''))
    FROM profiles p
    LEFT JOIN auth.users u ON u.id = p.id
   WHERE public.is_factory_switcher(v_uid)
      OR public.user_opens_factory(v_uid, COALESCE(p.active_factory_id, v_kubwa));
END;
$$;
REVOKE ALL ON FUNCTION public.admin_user_directory() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.admin_user_directory() TO authenticated;

NOTIFY pgrst, 'reload schema';
