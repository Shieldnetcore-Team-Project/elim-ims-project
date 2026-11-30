-- ============================================================================
-- Users kept per factory (user, 2026-11-30)
-- ----------------------------------------------------------------------------
-- The Admin Panel lists each factory's users on their own tab (Kubwa, Lugbe,
-- Jos), and Create user picks the factory. Here the database enforces it:
--   * user_opens_factory(): Chairman/Admin open every factory; anyone else
--     their home factory and factories an Admin allowed (factory_access).
--   * admin_provision_user(): an admin may create an account only in a
--     factory they may open (Chairman/Admin: any).
--   * set_user_factory(): moving an account needs both its current and its
--     new factory to be ones the admin may open.
-- Otherwise as 20261123100000. Safe to run again.
-- ============================================================================

CREATE OR REPLACE FUNCTION public.user_opens_factory(_uid uuid, _factory uuid)
RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public AS $$
  SELECT _uid IS NOT NULL AND _factory IS NOT NULL AND (
    public.is_factory_switcher(_uid)
    OR EXISTS (SELECT 1 FROM profiles p WHERE p.id = _uid
                 AND COALESCE(p.active_factory_id, (SELECT id FROM factories WHERE code = 'water')) = _factory)
    OR EXISTS (SELECT 1 FROM factory_access a WHERE a.user_id = _uid AND a.factory_id = _factory)
  );
$$;
REVOKE ALL ON FUNCTION public.user_opens_factory(uuid, uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.user_opens_factory(uuid, uuid) TO authenticated;

CREATE OR REPLACE FUNCTION public.set_user_factory(_user_id uuid, _factory_id uuid)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE
  v_uid uuid := auth.uid();
  v_old uuid;
BEGIN
  IF NOT (public.is_factory_switcher(v_uid)
          OR public.has_permission(v_uid, 'account-approvals'::module_key, 'write'::action_key)) THEN
    RAISE EXCEPTION 'Only the Chairman or Admin can change an account''s factory';
  END IF;
  IF NOT EXISTS (SELECT 1 FROM factories WHERE id = _factory_id) THEN
    RAISE EXCEPTION 'Unknown factory';
  END IF;
  -- Users are kept per factory: an admin who is not the Chairman/Admin moves
  -- accounts only between factories they may open themselves.
  IF NOT public.user_opens_factory(v_uid, _factory_id)
     OR NOT public.user_opens_factory(v_uid, COALESCE(
          (SELECT active_factory_id FROM profiles WHERE id = _user_id),
          (SELECT id FROM factories WHERE code = 'water'))) THEN
    RAISE EXCEPTION 'You can only manage users of the factories you work in' USING ERRCODE = '42501';
  END IF;

  SELECT active_factory_id INTO v_old FROM profiles WHERE id = _user_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Account not found'; END IF;
  IF v_old IS NOT DISTINCT FROM _factory_id THEN RETURN; END IF;

  UPDATE profiles
     SET active_factory_id = _factory_id,
         requested_factory_id = _factory_id
   WHERE id = _user_id;

  -- Factory-tied roles go with the account (a duplicate is dropped first).
  DELETE FROM user_roles ur
   WHERE ur.user_id = _user_id AND ur.factory_id IS NOT NULL AND ur.factory_id <> _factory_id
     AND EXISTS (SELECT 1 FROM user_roles w
                  WHERE w.user_id = ur.user_id AND w.role = ur.role AND w.factory_id = _factory_id);
  UPDATE user_roles SET factory_id = _factory_id
   WHERE user_id = _user_id AND factory_id IS NOT NULL AND factory_id <> _factory_id;

  INSERT INTO audit_logs (user_id, factory_id, action, entity, entity_id, old_value, new_value)
  VALUES (v_uid, _factory_id, 'set_user_factory', 'profiles', _user_id::text,
          jsonb_build_object('factory_id', v_old), jsonb_build_object('factory_id', _factory_id));
END;
$$;
REVOKE ALL ON FUNCTION public.set_user_factory(uuid, uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.set_user_factory(uuid, uuid) TO authenticated;

CREATE OR REPLACE FUNCTION public.admin_provision_user(
  target_id uuid,
  p_role text,
  p_department text DEFAULT NULL,
  p_factory_id uuid DEFAULT NULL,
  p_production_scope text DEFAULT NULL
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_uid uuid := auth.uid();
  v_profile profiles%ROWTYPE;
  v_factory uuid;
BEGIN
  IF NOT public.has_permission(v_uid, 'account-approvals'::module_key, 'write'::action_key) THEN
    RAISE EXCEPTION 'Insufficient permissions';
  END IF;

  IF p_role IS NULL OR trim(p_role) = '' THEN
    RAISE EXCEPTION 'A role must be selected';
  END IF;
  IF NOT EXISTS (SELECT 1 FROM roles WHERE slug = p_role) THEN
    RAISE EXCEPTION 'Unknown role: %', p_role;
  END IF;
  IF p_production_scope IS NOT NULL AND p_production_scope NOT IN ('NYLON','WATER','BOTH') THEN
    RAISE EXCEPTION 'Invalid production scope: %', p_production_scope;
  END IF;

  SELECT * INTO v_profile FROM profiles WHERE id = target_id FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Account not found';
  END IF;

  IF v_profile.status <> 'pending' THEN
    RAISE EXCEPTION 'This account is already provisioned (status: %)', v_profile.status;
  END IF;

  v_factory := COALESCE(p_factory_id, v_profile.requested_factory_id,
                        (SELECT id FROM factories WHERE code = 'water'));
  -- Users are kept per factory: only the Chairman/Admin create accounts in
  -- any factory; another admin only in a factory they may open themselves.
  IF NOT public.user_opens_factory(v_uid, v_factory) THEN
    RAISE EXCEPTION 'You can only create users for the factories you work in' USING ERRCODE = '42501';
  END IF;

  UPDATE profiles SET
    status = 'active',
    created_by = v_uid,
    approved_by = v_uid,
    approved_at = now(),
    role_requested = p_role,
    department = COALESCE(p_department, department),
    requested_factory_id = v_factory,
    active_factory_id = v_factory,
    production_scope = COALESCE(p_production_scope, production_scope),
    rejected_by = NULL, rejected_reason = NULL, rejected_at = NULL
  WHERE id = target_id;

  INSERT INTO user_roles (user_id, role, factory_id)
  VALUES (target_id, p_role, v_factory)
  ON CONFLICT (user_id, role, factory_id) DO NOTHING;

  INSERT INTO notifications (user_id, factory_id, title, body)
  VALUES (target_id, v_factory, 'Account created',
          'An administrator created your account. Sign in with the email and password you were given.');

  INSERT INTO audit_logs(user_id, factory_id, action, entity, entity_id, old_value, new_value)
  VALUES (v_uid, v_factory, 'admin_create_user', 'profiles', target_id::text,
          jsonb_build_object('status', v_profile.status),
          jsonb_build_object(
            'status', 'active',
            'role', p_role,
            'email', v_profile.email,
            'factory_id', v_factory,
            'production_scope', COALESCE(p_production_scope, v_profile.production_scope)
          ));

  RETURN jsonb_build_object('status', 'active', 'role', p_role);
END;
$$;

REVOKE ALL ON FUNCTION public.admin_provision_user(uuid, text, text, uuid, text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.admin_provision_user(uuid, text, text, uuid, text) TO authenticated;

NOTIFY pgrst, 'reload schema';
