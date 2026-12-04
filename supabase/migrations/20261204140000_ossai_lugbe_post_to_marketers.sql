-- ============================================================================
-- Ossai (Lugbe): add marketers -- existing or new -- and post to them
-- ----------------------------------------------------------------------------
-- User (2026-12-04): "allow ossai to have access to adding marketers either
-- from existing or as new"; asked, they chose "Post to Marketer too": Ossai
-- picks an existing marketer or adds a new one, and posts stock to them.
-- Where that happens:
--   * Warehouse › Stock → Post → Marketers: the marketer list (existing) with
--     "+ New marketer", and the posting form -- distribution / create
--     (WarehousePostMenu; sales_reps insert policy; the dispatch RPCs);
--     the page itself needs finished-goods / view;
--   * Marketer & Retail Accounts › Marketer & retail accounts → Add Marketer
--     -- distribution / create too (the page shows only to someone who
--     already sees Accounts' money; nothing here adds money rights).
-- For his account, per account (roles are not changed):
--   * rights: distribution view, create, submit, print, export;
--             finished-goods view, print, export; dashboard view;
--   * pages: Dashboard, Warehouse › Stock,
--            Marketer & Retail Accounts › Marketer & retail accounts.
-- distribution / create also shows Post → Company Retail Shop and Gift on the
-- same menu (one right covers all three).
-- Lugbe only: his account must be a Lugbe account; nothing changes for Kubwa
-- or anyone else. Matched by "Ossai" in name or email; nothing changes (a
-- notice says why) unless exactly one active account matches, it has a role
-- (an account with no role has no rights at all) and it is not an Admin /
-- Chairman. Audit-logged. Safe to run again.
-- ============================================================================

DO $$
DECLARE
  v_count int;
  v_user uuid;
  v_name text;
  v_status text;
  v_home uuid;
  v_factory uuid;
  v_before jsonb;
  v_list text;
BEGIN
  v_count := (SELECT count(*) FROM profiles
               WHERE COALESCE(full_name, '') ~* 'ossai' OR COALESCE(email, '') ~* 'ossai');
  IF v_count <> 1 THEN
    v_list := (SELECT string_agg(format('%s <%s> %s', full_name, email, status), '; ') FROM profiles
                WHERE COALESCE(full_name, '') ~* 'ossai' OR COALESCE(email, '') ~* 'ossai');
    RAISE NOTICE 'Skipped: % accounts match Ossai (%) -- nothing changed', v_count, COALESCE(v_list, 'none');
    RETURN;
  END IF;

  SELECT id, COALESCE(full_name, email), status, active_factory_id INTO v_user, v_name, v_status, v_home
    FROM profiles WHERE COALESCE(full_name, '') ~* 'ossai' OR COALESCE(email, '') ~* 'ossai';
  IF public.has_role(v_user, 'super_admin') OR public.has_role(v_user, 'chairman') THEN
    RAISE NOTICE 'Skipped: % is an Admin / Chairman -- already has every right', v_name;
    RETURN;
  END IF;
  IF v_status IS DISTINCT FROM 'active' THEN
    RAISE NOTICE 'Skipped: % is "%" -- approve the account first, then run this again', v_name, v_status;
    RETURN;
  END IF;
  IF NOT EXISTS (SELECT 1 FROM user_roles WHERE user_id = v_user) THEN
    RAISE NOTICE 'Skipped: % has no role -- give him his role in Admin Panel → Users, then run this again', v_name;
    RETURN;
  END IF;
  v_factory := (SELECT id FROM factories WHERE code = 'lugbe');
  IF v_factory IS NULL OR v_home IS DISTINCT FROM v_factory THEN
    RAISE NOTICE 'Skipped: % is not a Lugbe Factory account -- nothing changed (Kubwa is left as it is)', v_name;
    RETURN;
  END IF;

  v_before := jsonb_build_object(
    'overrides', (SELECT COALESCE(jsonb_agg(to_jsonb(o) - 'user_id'), '[]'::jsonb)
                    FROM permission_overrides o WHERE o.user_id = v_user),
    'pages', (SELECT COALESCE(jsonb_agg(jsonb_build_object('page', page_id, 'granted', granted)), '[]'::jsonb)
                FROM user_page_access WHERE user_id = v_user));

  INSERT INTO permission_overrides (user_id, module, action, granted)
  SELECT v_user, m::module_key, a::action_key, true
    FROM (VALUES
      ('distribution', 'view'), ('distribution', 'create'), ('distribution', 'submit'),
      ('distribution', 'print'), ('distribution', 'export'),
      ('finished-goods', 'view'), ('finished-goods', 'print'), ('finished-goods', 'export'),
      ('dashboard', 'view')) AS t(m, a)
  ON CONFLICT (user_id, module, action) DO UPDATE SET granted = true, granted_at = now();

  INSERT INTO user_page_access (user_id, page_id, granted)
  SELECT v_user, p, true
    FROM unnest(ARRAY['Dashboard', 'Warehouse › Stock',
                      'Marketer & Retail Accounts › Marketer & retail accounts']) AS p
  ON CONFLICT (user_id, page_id) DO UPDATE SET granted = true, granted_at = now();

  INSERT INTO audit_logs(user_id, factory_id, action, entity, entity_id, old_value, new_value)
  VALUES (auth.uid(), v_factory, 'grant_permission', 'permission_overrides', v_user::text, v_before,
          jsonb_build_object(
            'rights', jsonb_build_array('distribution: view/create/submit/print/export',
                                        'finished-goods: view/print/export', 'dashboard: view'),
            'pages', 'Dashboard, Warehouse › Stock, Marketer & retail accounts',
            'reason', format('%s adds marketers (existing or new) and posts to them, Lugbe (2026-12-04)', v_name)));
  RAISE NOTICE '% can now add marketers (existing or new) and post to them in Lugbe', v_name;
END $$;

NOTIFY pgrst, 'reload schema';
