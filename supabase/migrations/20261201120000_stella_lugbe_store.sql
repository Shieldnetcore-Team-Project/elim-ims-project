-- ============================================================================
-- Stella Dauda: the Lugbe Store
-- ----------------------------------------------------------------------------
-- User (2026-12-01): "please allow STELLA DAUDA (daudastella56@gmail.com)
-- access to her page, store, we are seeing access denied from her page".
-- For her account, in Lugbe only (Kubwa is not touched):
--   * role: Store (store_keeper) in Lugbe -- roles she already has are kept;
--   * rights, set per account so they hold whatever the role says:
--       raw-materials        view, create, edit, submit, print, export
--                            (Raw Materials, restock / receive, stock counts,
--                             Issued out, Brands)
--       production-requests  view, approve, reject, confirm, print, export
--                            (Requests: approve and issue to Production)
--       goods-receiving      view, confirm, reject  (accept QC-passed deliveries)
--       preform-production   view, create, submit   (Preform Inventory, issue preforms)
--       suppliers view, dashboard view
--   * pages: Dashboard and every Store tab (Raw Materials, Preform Inventory,
--     Requests, Issue preforms, Issued out, Jugs, Brands).
-- Matched by her email; nothing changes (a notice says why) unless exactly
-- one account has it, it is a Lugbe account and not an Admin / Chairman.
-- Audit-logged. Safe to run again.
-- ============================================================================

DO $$
DECLARE
  v_email constant text := 'daudastella56@gmail.com';
  v_count int;
  v_user uuid;
  v_name text;
  v_factory uuid := (SELECT id FROM factories WHERE code = 'lugbe');
  v_before jsonb;
BEGIN
  v_count := (SELECT count(*) FROM profiles WHERE lower(btrim(email)) = v_email);
  IF v_count <> 1 THEN
    RAISE NOTICE 'Skipped: % accounts have % -- give the rights in Admin Panel → Users', v_count, v_email;
    RETURN;
  END IF;
  v_user := (SELECT id FROM profiles WHERE lower(btrim(email)) = v_email);
  v_name := (SELECT COALESCE(full_name, email) FROM profiles WHERE id = v_user);
  IF public.has_role(v_user, 'super_admin') OR public.has_role(v_user, 'chairman') THEN
    RAISE NOTICE 'Skipped: % is an Admin / Chairman -- not changed', v_name;
    RETURN;
  END IF;
  IF v_factory IS NULL OR (SELECT active_factory_id FROM profiles WHERE id = v_user) IS DISTINCT FROM v_factory THEN
    RAISE NOTICE 'Skipped: % is not a Lugbe Factory account -- nothing changed (Kubwa is left as it is)', v_name;
    RETURN;
  END IF;
  IF (SELECT status FROM profiles WHERE id = v_user) <> 'active' THEN
    RAISE NOTICE 'Skipped: % is not active (status %) -- approve or reactivate the account first',
      v_name, (SELECT status FROM profiles WHERE id = v_user);
    RETURN;
  END IF;

  v_before := jsonb_build_object(
    'roles', (SELECT COALESCE(jsonb_agg(jsonb_build_object('role', role, 'factory_id', factory_id)), '[]'::jsonb)
                FROM user_roles WHERE user_id = v_user),
    'overrides', (SELECT COALESCE(jsonb_agg(to_jsonb(o) - 'user_id'), '[]'::jsonb)
                    FROM permission_overrides o WHERE o.user_id = v_user),
    'pages', (SELECT COALESCE(jsonb_agg(jsonb_build_object('page', page_id, 'granted', granted)), '[]'::jsonb)
                FROM user_page_access WHERE user_id = v_user));

  INSERT INTO user_roles (user_id, role, factory_id)
  SELECT v_user, r.slug, v_factory FROM roles r WHERE r.slug = 'store_keeper'
  ON CONFLICT (user_id, role, factory_id) DO NOTHING;

  INSERT INTO permission_overrides (user_id, module, action, granted)
  SELECT v_user, m::module_key, a::action_key, true
    FROM (VALUES
      ('raw-materials', 'view'), ('raw-materials', 'create'), ('raw-materials', 'edit'),
      ('raw-materials', 'submit'), ('raw-materials', 'print'), ('raw-materials', 'export'),
      ('production-requests', 'view'), ('production-requests', 'approve'), ('production-requests', 'reject'),
      ('production-requests', 'confirm'), ('production-requests', 'print'), ('production-requests', 'export'),
      ('goods-receiving', 'view'), ('goods-receiving', 'confirm'), ('goods-receiving', 'reject'),
      ('preform-production', 'view'), ('preform-production', 'create'), ('preform-production', 'submit'),
      ('suppliers', 'view'), ('dashboard', 'view')) AS t(m, a)
  ON CONFLICT (user_id, module, action) DO UPDATE SET granted = true, granted_at = now();

  INSERT INTO user_page_access (user_id, page_id, granted)
  SELECT v_user, p, true FROM unnest(ARRAY[
    'Dashboard',
    'Store › Raw Materials', 'Store › Preform Inventory', 'Store › Requests', 'Store › Issue preforms',
    'Store › Issued out', 'Store › Jugs', 'Store › Brands']) AS p
  ON CONFLICT (user_id, page_id) DO UPDATE SET granted = true, granted_at = now();

  INSERT INTO audit_logs(user_id, factory_id, action, entity, entity_id, old_value, new_value)
  VALUES (auth.uid(), v_factory, 'grant_permission', 'permission_overrides', v_user::text, v_before,
          jsonb_build_object(
            'roles', jsonb_build_array('store_keeper'),
            'rights', jsonb_build_array('raw-materials: view/create/edit/submit/print/export',
                                        'production-requests: view/approve/reject/confirm/print/export',
                                        'goods-receiving: view/confirm/reject',
                                        'preform-production: view/create/submit', 'suppliers: view'),
            'pages', 'Dashboard and every Store tab',
            'reason', format('%s works the Lugbe Store; her Store page showed access denied (2026-12-01)', v_name)));
  RAISE NOTICE '% can now open the Lugbe Store (every Store tab)', v_name;
END $$;

NOTIFY pgrst, 'reload schema';
