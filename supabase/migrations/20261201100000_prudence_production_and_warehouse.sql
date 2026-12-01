-- ============================================================================
-- Prudence: production manager and Warehouse, end to end
-- ----------------------------------------------------------------------------
-- User (2026-12-01): Prudence (chinoyeprudencia@gmail.com, Lugbe Factory)
-- "should be able to take stock of products into the system, releases to
-- warehouse and post the marketers, distributors and retail, as she is the
-- production manager and warehouse too". For her account, in her own factory:
--   * roles: Production (record batches, take stock of the hall, release to
--     the Warehouse) and Store Officer (the Warehouse role: Stock, accept
--     releases, returns, Finished Products, posting). Roles she already has
--     are kept;
--   * rights, set per account so they hold whatever the roles say:
--       production      view, create, edit, submit, print, export, confirm, reject
--       finished-goods  view, create (restock / take stock in), print, export
--       distribution    view, create, submit, print, export  (post to marketers
--                                                             and the Retail Shop)
--       sales           view, create, submit, print, export  (post to distributors)
--       customers       view, create, edit                   (pick / add a distributor)
--   * pages: Dashboard, Production › Production, Production › Products Report
--     and every Warehouse tab;
--   * accepting her own releases: accept_production_release refuses the
--     person who released the goods. She does both jobs, so she -- and only
--     someone listed in release_self_accept -- may accept her own, and only
--     for products of the factory she is listed for (Lugbe). Everyone else
--     still needs a second person. Gideon's sachet rule is unchanged.
-- Lugbe only (user, 2026-12-01: "any adjustment we do in Lugbe, let it be for
-- just Lugbe, as Kubwa is stable"): her roles are tied to Lugbe and nothing
-- here changes how Kubwa works for anyone.
-- No product limits are added: she handles every product.
-- Matched by her email; nothing changes (a notice says why) unless exactly
-- one account has it and it is not an Admin / Chairman. Audit-logged. Safe
-- to run again.
-- ============================================================================

-- 1. Who may accept a release they made themselves ---------------------------
CREATE TABLE IF NOT EXISTS public.release_self_accept (
  user_id uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  factory_id uuid NOT NULL REFERENCES public.factories(id) ON DELETE CASCADE,
  reason text NOT NULL,
  granted_at timestamptz NOT NULL DEFAULT now(),
  PRIMARY KEY (user_id, factory_id)
);
ALTER TABLE public.release_self_accept ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.release_self_accept FROM anon, authenticated;
GRANT ALL ON public.release_self_accept TO service_role;

-- An earlier version of this file created the table keyed by user only (no
-- factory). Upgrade it in place: existing rows are Lugbe's (Prudence).
ALTER TABLE public.release_self_accept ADD COLUMN IF NOT EXISTS factory_id uuid REFERENCES public.factories(id) ON DELETE CASCADE;
UPDATE public.release_self_accept
   SET factory_id = (SELECT id FROM public.factories WHERE code = 'lugbe')
 WHERE factory_id IS NULL;
ALTER TABLE public.release_self_accept ALTER COLUMN factory_id SET NOT NULL;
DO $$
DECLARE c text;
BEGIN
  -- Key: (user, factory). Drop an old key on user only.
  FOR c IN SELECT con.conname FROM pg_constraint con
            WHERE con.conrelid = 'public.release_self_accept'::regclass AND con.contype = 'p'
              AND array_length(con.conkey, 1) = 1
  LOOP
    EXECUTE format('ALTER TABLE public.release_self_accept DROP CONSTRAINT %I', c);
  END LOOP;
  IF NOT EXISTS (SELECT 1 FROM pg_constraint con
                  WHERE con.conrelid = 'public.release_self_accept'::regclass AND con.contype = 'p') THEN
    ALTER TABLE public.release_self_accept ADD PRIMARY KEY (user_id, factory_id);
  END IF;
END $$;

-- As 20261109100000 (Sachet Water for someone assigned it by name), plus
-- anyone listed in release_self_accept for the factory the product is in.
CREATE OR REPLACE FUNCTION public._may_accept_own_release(p_user uuid, p_product uuid)
RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public AS $$
  SELECT EXISTS (SELECT 1 FROM release_self_accept s JOIN products p ON p.id = p_product
                  WHERE s.user_id = p_user AND s.factory_id = p.factory_id)
      OR (to_regclass('public.user_product_rules') IS NOT NULL
          AND EXISTS (
            SELECT 1 FROM user_product_rules r JOIN products p ON p.id = p_product
             WHERE r.user_id = p_user
               AND p.name ~* '(sachet|satchet)'
               AND p.name ~* r.name_pattern));
$$;
REVOKE ALL ON FUNCTION public._may_accept_own_release(uuid, uuid) FROM PUBLIC, anon, authenticated;

-- For the screen (2026-12-01): may the signed-in person accept releases they
-- made themselves in this factory? Shows Prudence the Accept / Refuse buttons
-- on her own releases (the database checks again when she accepts).
CREATE OR REPLACE FUNCTION public.my_release_self_accept(p_factory uuid)
RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public AS $f$
  SELECT EXISTS (SELECT 1 FROM release_self_accept s WHERE s.user_id = auth.uid() AND s.factory_id = p_factory);
$f$;
REVOKE ALL ON FUNCTION public.my_release_self_accept(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.my_release_self_accept(uuid) TO authenticated;

-- 2. Prudence ---------------------------------------------------------------
DO $$
DECLARE
  v_email constant text := 'chinoyeprudencia@gmail.com';
  v_count int;
  v_user uuid;
  v_name text;
  v_factory uuid;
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
  -- Lugbe only: her account must be a Lugbe account.
  v_factory := (SELECT id FROM factories WHERE code = 'lugbe');
  IF v_factory IS NULL OR (SELECT active_factory_id FROM profiles WHERE id = v_user) IS DISTINCT FROM v_factory THEN
    RAISE NOTICE 'Skipped: % is not a Lugbe Factory account -- nothing changed (Kubwa is left as it is)', v_name;
    RETURN;
  END IF;

  v_before := jsonb_build_object(
    'roles', (SELECT COALESCE(jsonb_agg(jsonb_build_object('role', role, 'factory_id', factory_id)), '[]'::jsonb)
                FROM user_roles WHERE user_id = v_user),
    'overrides', (SELECT COALESCE(jsonb_agg(to_jsonb(o) - 'user_id'), '[]'::jsonb)
                    FROM permission_overrides o WHERE o.user_id = v_user));

  INSERT INTO user_roles (user_id, role, factory_id)
  SELECT v_user, r.slug, v_factory FROM roles r WHERE r.slug IN ('production', 'store_officer')
  ON CONFLICT (user_id, role, factory_id) DO NOTHING;

  INSERT INTO permission_overrides (user_id, module, action, granted)
  SELECT v_user, m::module_key, a::action_key, true
    FROM (VALUES
      ('production', 'view'), ('production', 'create'), ('production', 'edit'), ('production', 'submit'),
      ('production', 'print'), ('production', 'export'), ('production', 'confirm'), ('production', 'reject'),
      ('finished-goods', 'view'), ('finished-goods', 'create'), ('finished-goods', 'print'), ('finished-goods', 'export'),
      ('distribution', 'view'), ('distribution', 'create'), ('distribution', 'submit'),
      ('distribution', 'print'), ('distribution', 'export'),
      ('sales', 'view'), ('sales', 'create'), ('sales', 'submit'), ('sales', 'print'), ('sales', 'export'),
      ('customers', 'view'), ('customers', 'create'), ('customers', 'edit'),
      ('dashboard', 'view')) AS t(m, a)
  ON CONFLICT (user_id, module, action) DO UPDATE SET granted = true, granted_at = now();

  INSERT INTO user_page_access (user_id, page_id, granted)
  SELECT v_user, p, true FROM unnest(ARRAY[
    'Dashboard',
    'Production › Production', 'Production › Products Report',
    'Warehouse › Stock', 'Warehouse › Activity Log', 'Warehouse › Products Report',
    'Warehouse › Returns Report', 'Warehouse › Returns', 'Warehouse › Finished Products']) AS p
  ON CONFLICT (user_id, page_id) DO UPDATE SET granted = true, granted_at = now();

  INSERT INTO release_self_accept (user_id, factory_id, reason)
  VALUES (v_user, v_factory, 'Production manager and Warehouse in one person (user, 2026-12-01)')
  ON CONFLICT (user_id, factory_id) DO NOTHING;

  INSERT INTO audit_logs(user_id, factory_id, action, entity, entity_id, old_value, new_value)
  VALUES (auth.uid(), v_factory, 'grant_permission', 'permission_overrides', v_user::text, v_before,
          jsonb_build_object(
            'roles', jsonb_build_array('production', 'store_officer'),
            'rights', jsonb_build_array('production: view/create/edit/submit/print/export/confirm/reject',
                                        'finished-goods: view/create/print/export',
                                        'distribution: view/create/submit/print/export',
                                        'sales: view/create/submit/print/export', 'customers: view/create/edit'),
            'pages', 'Dashboard, Production, Products Report, every Warehouse tab',
            'self_accept_releases', true,
            'reason', format('%s is production manager and Warehouse (2026-12-01)', v_name)));
  RAISE NOTICE '% can now record and release production, accept releases and post to marketers, distributors and the Retail Shop', v_name;
END $$;

NOTIFY pgrst, 'reload schema';
