-- ============================================================================
-- Odun (Odunayo) Akinyele: open his Production page, Lugbe
-- ----------------------------------------------------------------------------
-- User (2026-12-04): "odun akinyele is denied access to his production page,
-- please check and fix it in lugbe".
-- The Production page opens only when both hold (RequireAccess):
--   1. the account has production / view -- from a role (user_roles +
--      role_permissions) or a per-account right (permission_overrides). An
--      account with no user_roles row has no rights at all, and a right set
--      to "no" (granted = false) beats the role;
--   2. Admin Panel → Users → Page access hasn't hidden
--      "Production › Production" (user_page_access granted = false).
-- For his account this makes sure of each, in Lugbe:
--   * role: Production, tied to Lugbe (roles he has are kept);
--   * rights: production view, create, edit, submit, print, export and
--     dashboard view -- set "yes" even where an earlier "no" was stored;
--   * pages: Dashboard, Production › Production, Production › Products Report;
--   * an account with no factory gets Lugbe as its home factory.
-- Lugbe only: nothing here changes Kubwa or anyone else.
-- Matched by name (Akinyele, else Odun / Odunayo) or email; nothing changes
-- (a notice says why) unless exactly one active account matches and it is
-- not an Admin / Chairman. Audit-logged. Safe to run again.
-- ============================================================================

DO $$
DECLARE
  v_count int;
  v_user uuid;
  v_name text;
  v_status text;
  v_factory uuid;
  v_home uuid;
  v_before jsonb;
  v_list text;
BEGIN
  -- Akinyele first; only if no account carries it, fall back to Odun / Odunayo.
  CREATE TEMP TABLE _odun ON COMMIT DROP AS
    SELECT id FROM profiles
     WHERE COALESCE(full_name, '') ~* 'akinyele' OR COALESCE(email, '') ~* 'akinyele';
  IF NOT EXISTS (SELECT 1 FROM _odun) THEN
    INSERT INTO _odun
    SELECT id FROM profiles
     WHERE COALESCE(full_name, '') ~* '\modun(ayo)?\M'
        OR COALESCE(username, '') ~* '^odun'
        OR COALESCE(email, '') ~* '^odun';
  END IF;

  v_count := (SELECT count(*) FROM _odun);
  IF v_count <> 1 THEN
    v_list := (SELECT string_agg(format('%s <%s> %s', p.full_name, p.email, p.status), '; ')
                 FROM profiles p JOIN _odun o ON o.id = p.id);
    RAISE NOTICE 'Skipped: % accounts match Odun Akinyele (%) -- nothing changed; give Production in Admin Panel → Users',
      v_count, COALESCE(v_list, 'none');
    RETURN;
  END IF;

  v_user := (SELECT id FROM _odun);
  SELECT COALESCE(full_name, email), status, active_factory_id INTO v_name, v_status, v_home
    FROM profiles WHERE id = v_user;
  IF public.has_role(v_user, 'super_admin') OR public.has_role(v_user, 'chairman') THEN
    RAISE NOTICE 'Skipped: % is an Admin / Chairman -- already sees every page', v_name;
    RETURN;
  END IF;
  IF v_status IS DISTINCT FROM 'active' THEN
    RAISE NOTICE 'Skipped: % is "%" -- approve the account first (Admin Panel → Account approvals), then run this again',
      v_name, v_status;
    RETURN;
  END IF;

  v_factory := (SELECT id FROM factories WHERE code = 'lugbe');
  IF v_factory IS NULL THEN
    RAISE NOTICE 'Skipped: no Lugbe factory';
    RETURN;
  END IF;

  v_before := jsonb_build_object(
    'home_factory', v_home,
    'roles', (SELECT COALESCE(jsonb_agg(jsonb_build_object('role', role, 'factory_id', factory_id)), '[]'::jsonb)
                FROM user_roles WHERE user_id = v_user),
    'overrides', (SELECT COALESCE(jsonb_agg(to_jsonb(o) - 'user_id'), '[]'::jsonb)
                    FROM permission_overrides o WHERE o.user_id = v_user),
    'pages', (SELECT COALESCE(jsonb_agg(jsonb_build_object('page', page_id, 'granted', granted)), '[]'::jsonb)
                FROM user_page_access WHERE user_id = v_user));

  IF v_home IS NULL THEN
    UPDATE profiles SET active_factory_id = v_factory WHERE id = v_user;
  ELSIF v_home IS DISTINCT FROM v_factory THEN
    RAISE NOTICE '% opens in another factory -- switch to Lugbe from Admin › Factory if he works in Lugbe', v_name;
  END IF;

  INSERT INTO user_roles (user_id, role, factory_id)
  SELECT v_user, r.slug, v_factory FROM roles r WHERE r.slug = 'production'
  ON CONFLICT (user_id, role, factory_id) DO NOTHING;

  INSERT INTO permission_overrides (user_id, module, action, granted)
  SELECT v_user, m::module_key, a::action_key, true
    FROM (VALUES
      ('production', 'view'), ('production', 'create'), ('production', 'edit'),
      ('production', 'submit'), ('production', 'print'), ('production', 'export'),
      ('dashboard', 'view')) AS t(m, a)
  ON CONFLICT (user_id, module, action) DO UPDATE SET granted = true, granted_at = now();

  INSERT INTO user_page_access (user_id, page_id, granted)
  SELECT v_user, p, true
    FROM unnest(ARRAY['Dashboard', 'Production › Production', 'Production › Products Report']) AS p
  ON CONFLICT (user_id, page_id) DO UPDATE SET granted = true, granted_at = now();

  INSERT INTO audit_logs(user_id, factory_id, action, entity, entity_id, old_value, new_value)
  VALUES (auth.uid(), v_factory, 'grant_permission', 'permission_overrides', v_user::text, v_before,
          jsonb_build_object(
            'roles', jsonb_build_array('production'),
            'rights', jsonb_build_array('production: view/create/edit/submit/print/export', 'dashboard: view'),
            'pages', 'Dashboard, Production › Production, Production › Products Report',
            'reason', format('%s was denied his Production page in Lugbe (2026-12-04)', v_name)));
  RAISE NOTICE '% can now open Production (Lugbe). Before: %', v_name, v_before;
END $$;

NOTIFY pgrst, 'reload schema';
