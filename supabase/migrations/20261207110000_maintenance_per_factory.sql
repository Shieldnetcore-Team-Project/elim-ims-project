-- ============================================================================
-- Maintenance is separate in each factory (7 Dec 2026)
-- ----------------------------------------------------------------------------
-- User (2026-12-07): Lugbe's maintenance notifications must not show in Kubwa;
-- isolate the maintenance logs so neither factory sees the other's, in any
-- activity. The pages already list one factory at a time; this makes the
-- database refuse the other factory's records too.
--   * Every maintenance table, vehicles and drivers: only rows of a factory the
--     account may open (my_factories(): its own, one an Admin allowed, and
--     every factory for the Chairman / Admin, who switch between them).
--   * The same for posting, changing or deleting, and for the fuel, parts and
--     petrol sheets.
--   * Audit logs: maintenance and vehicle entries likewise.
-- No record is changed. Needs 20261206140000. Safe to run again.
-- ============================================================================

CREATE OR REPLACE FUNCTION public._assert_my_factory(p_factory uuid)
RETURNS void LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public AS $$
BEGIN
  -- No signed-in user = the SQL Editor or a server job.
  IF auth.uid() IS NOT NULL
     AND NOT EXISTS (SELECT 1 FROM public.my_factories() f WHERE f.id = p_factory) THEN
    RAISE EXCEPTION 'This maintenance record belongs to another factory';
  END IF;
END;
$$;
REVOKE ALL ON FUNCTION public._assert_my_factory(uuid) FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION public._maintenance_own_factory()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
BEGIN
  IF TG_OP <> 'INSERT' THEN PERFORM public._assert_my_factory(OLD.factory_id); END IF;
  IF TG_OP = 'DELETE' THEN RETURN OLD; END IF;
  PERFORM public._assert_my_factory(NEW.factory_id);
  RETURN NEW;
END;
$$;
REVOKE ALL ON FUNCTION public._maintenance_own_factory() FROM PUBLIC, anon, authenticated;

-- Reading (restrictive: on top of the permission policies) and writing.
DO $$
DECLARE t text;
BEGIN
  FOREACH t IN ARRAY ARRAY['maintenance_requests', 'maintenance_purchases', 'maintenance_parts', 'maintenance_logs',
                           'maintenance_stock_movements', 'maintenance_issue_requests', 'maintenance_expenses',
                           'maintenance_petrol_money', 'vehicles', 'drivers'] LOOP
    EXECUTE format('DROP POLICY IF EXISTS "own factory only" ON public.%I', t);
    EXECUTE format('CREATE POLICY "own factory only" ON public.%I AS RESTRICTIVE FOR ALL TO authenticated
                      USING (factory_id IN (SELECT f.id FROM public.my_factories() f))
                      WITH CHECK (factory_id IN (SELECT f.id FROM public.my_factories() f))', t);
    EXECUTE format('DROP TRIGGER IF EXISTS own_factory_only ON public.%I', t);
    EXECUTE format('CREATE TRIGGER own_factory_only BEFORE INSERT OR UPDATE OR DELETE ON public.%I
                      FOR EACH ROW EXECUTE FUNCTION public._maintenance_own_factory()', t);
  END LOOP;
END $$;

-- A requisition's items follow the requisition.
DROP POLICY IF EXISTS "own factory only" ON public.maintenance_request_items;
CREATE POLICY "own factory only" ON public.maintenance_request_items AS RESTRICTIVE FOR ALL TO authenticated
  USING (EXISTS (SELECT 1 FROM public.maintenance_requests r WHERE r.id = request_id));

DROP POLICY IF EXISTS "maintenance entries own factory only" ON public.audit_logs;
CREATE POLICY "maintenance entries own factory only" ON public.audit_logs AS RESTRICTIVE FOR SELECT TO authenticated
  USING (factory_id IS NULL
         OR NOT (COALESCE(entity, '') LIKE 'maintenance%' OR COALESCE(entity, '') IN ('vehicles', 'drivers')
                 OR action::text LIKE '%maintenance%')
         OR factory_id IN (SELECT f.id FROM public.my_factories() f));

-- The sheets and the Store receipts run with full rights, so each checks the
-- factory itself: one line is added to the function as it stands.
DO $$
DECLARE x record; v_def text; v_new text;
BEGIN
  FOR x IN SELECT * FROM (VALUES
      ('public.maintenance_stock_sheet(uuid,date,date)', '\nBEGIN\r?\n', 'p_factory'),
      ('public.maintenance_parts_sheet(uuid,date,date)', '\nBEGIN\r?\n', 'p_factory'),
      ('public.maintenance_petrol_ledger(uuid,date,date)', '\nBEGIN\r?\n', 'p_factory'),
      ('public.maintenance_receive_stock(jsonb)', '\nBEGIN\r?\n', 'v_factory'),
      ('public.maintenance_remove_receipt(uuid)', '''Receipt not found'';\s+END IF;\r?\n', 'v.factory_id')
    ) v(fn, anchor, factory) LOOP
    v_def := pg_get_functiondef(x.fn::regprocedure);
    CONTINUE WHEN position('_assert_my_factory' IN v_def) > 0;
    v_new := regexp_replace(v_def, '(' || x.anchor || ')',
                            E'\\1  PERFORM public._assert_my_factory(' || x.factory || E');\n');
    IF v_new = v_def THEN RAISE EXCEPTION 'Could not add the factory check to %', x.fn; END IF;
    EXECUTE v_new;
  END LOOP;
END $$;

NOTIFY pgrst, 'reload schema';
