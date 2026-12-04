-- ============================================================================
-- Store issues: each person sees only what was issued to them
-- ----------------------------------------------------------------------------
-- User (2026-12-04): "isolate stocks issued from both factories, except if the
-- stocks are issued directly to each other ... stocks issued to odun, odun
-- should only see stocks issued to him by the store ... the same thing with
-- stocks issued to pm kubwa ... and also to qc". Asked, they chose:
--   * each PM keeps their OWN Process Material balance;
--   * Admin, Chairman and the Store (who issue) still see everything;
--   * old issues made before the Store named the person (to "Production" /
--     "Quality Control" with no name) stay visible to the whole department.
-- Both factories. A Kubwa Store issue named to someone in Lugbe is theirs too
-- (issued_to_user), as before.
--
-- _sees_all_issues(user)   Admin / Chairman, or anyone who may issue from the
--                          Store (raw-materials write -- issue_raw_material's
--                          own check).
-- Quality Control
--   qc_store_receipts  (Received from Store) only the receipts named to me, or
--                      named to nobody (restrictive policy);
--   qc_store_usage     only what I used;
--   preform_issues     only preforms issued to me as operator, or to nobody;
--   confirming / rejecting a receipt named to someone else is refused
--   (trigger); qc_record_store_usage checks MY stock: confirmed receipts
--   named to me (or to nobody) less what I used.
-- Production (the PM)
--   production_store_issues  only issues named to me (or to nobody);
--   Process Material: from 5 Dec 2026 each PM's lines are their own --
--     options list only materials issued to me (or that I report on), Qty In
--     counts only issues to me since my last line, my lines chain only from
--     my own earlier lines, and only I (or Admin / Store) see or change them.
--     Lines dated before 5 Dec stay one shared chain per factory exactly as
--     they were (nothing already saved is re-chained or hidden). A PM's first
--     own day opens at their own last line, else the factory's last shared
--     balance -- adjust the Opening on that first day if it isn't theirs.
-- ============================================================================

-- ---------------------------------------------------------------- helpers
CREATE OR REPLACE FUNCTION public._sees_all_issues(p_user uuid)
RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public AS $$
  SELECT p_user IS NULL
      OR public.has_role(p_user, 'super_admin') OR public.has_role(p_user, 'chairman')
      OR public.has_permission(p_user, 'raw-materials'::module_key, 'write'::action_key);
$$;
REVOKE ALL ON FUNCTION public._sees_all_issues(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public._sees_all_issues(uuid) TO authenticated;

-- Is an issue named to p_to mine to see?
CREATE OR REPLACE FUNCTION public._issue_is_mine(p_to uuid)
RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public AS $$
  SELECT p_to IS NULL OR p_to = auth.uid() OR public._sees_all_issues(auth.uid());
$$;
REVOKE ALL ON FUNCTION public._issue_is_mine(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public._issue_is_mine(uuid) TO authenticated;

-- Process Material lines from this day on belong to the PM who made them.
CREATE OR REPLACE FUNCTION public._pm_isolation_from()
RETURNS date LANGUAGE sql IMMUTABLE AS $$ SELECT DATE '2026-12-05' $$;

-- ---------------------------------------------------------------- QC
DROP POLICY IF EXISTS "qc store receipts mine" ON public.qc_store_receipts;
CREATE POLICY "qc store receipts mine" ON public.qc_store_receipts AS RESTRICTIVE FOR SELECT TO authenticated
  USING (public._issue_is_mine(issued_to_user));

DROP POLICY IF EXISTS "qc store usage mine" ON public.qc_store_usage;
CREATE POLICY "qc store usage mine" ON public.qc_store_usage AS RESTRICTIVE FOR SELECT TO authenticated
  USING (used_by = auth.uid() OR public._sees_all_issues(auth.uid()));

DO $$
BEGIN
  IF to_regclass('public.preform_issues') IS NOT NULL THEN
    EXECUTE 'DROP POLICY IF EXISTS "preform issues mine" ON public.preform_issues';
    EXECUTE 'CREATE POLICY "preform issues mine" ON public.preform_issues AS RESTRICTIVE FOR SELECT TO authenticated
               USING (public._issue_is_mine(operator_id))';
  END IF;
END $$;

-- Only the person a receipt is named to confirms or rejects it.
CREATE OR REPLACE FUNCTION public._qc_receipt_named_only()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
BEGIN
  IF NEW.status IS DISTINCT FROM OLD.status AND NEW.status IN ('confirmed', 'rejected')
     AND OLD.issued_to_user IS NOT NULL
     AND auth.uid() IS NOT NULL
     AND auth.uid() <> OLD.issued_to_user
     AND NOT public._sees_all_issues(auth.uid()) THEN
    RAISE EXCEPTION 'This stock was issued to %; only they can confirm or reject it',
      COALESCE((SELECT COALESCE(NULLIF(full_name, ''), email) FROM profiles WHERE id = OLD.issued_to_user), 'someone else');
  END IF;
  RETURN NEW;
END;
$$;
DROP TRIGGER IF EXISTS trg_qc_receipt_named_only ON public.qc_store_receipts;
CREATE TRIGGER trg_qc_receipt_named_only BEFORE UPDATE OF status ON public.qc_store_receipts
  FOR EACH ROW EXECUTE FUNCTION public._qc_receipt_named_only();

-- As 20261026120000, except what is available: my own stock.
CREATE OR REPLACE FUNCTION public.qc_record_store_usage(payload jsonb)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE
  v_uid uuid := auth.uid();
  v_material uuid := NULLIF(payload->>'material_id', '')::uuid;
  v_qty numeric := NULLIF(payload->>'quantity', '')::numeric;
  v_reason text := btrim(COALESCE(payload->>'reason', ''));
  v_client uuid := NULLIF(payload->>'client_ref', '')::uuid;
  v_dept text := NULLIF(payload->>'issued_to_department', '');
  v_to_user uuid := NULLIF(payload->>'issued_to_user', '')::uuid;
  v_m raw_materials%ROWTYPE;
  v_available numeric;
  v_all boolean := public._sees_all_issues(auth.uid());
  v_id uuid;
BEGIN
  IF NOT public.has_permission(v_uid, 'goods-receiving'::module_key, 'submit'::action_key) THEN
    RAISE EXCEPTION 'Insufficient permissions';
  END IF;
  IF v_client IS NOT NULL THEN
    SELECT id INTO v_id FROM qc_store_usage WHERE client_ref = v_client;
    IF FOUND THEN RETURN jsonb_build_object('id', v_id, 'duplicate', true); END IF;
  END IF;
  SELECT * INTO v_m FROM raw_materials WHERE id = v_material FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Material not found'; END IF;
  IF NOT EXISTS (SELECT 1 FROM user_roles ur
                  WHERE ur.user_id = v_uid AND (ur.factory_id IS NULL OR ur.factory_id = v_m.factory_id)) THEN
    RAISE EXCEPTION 'Insufficient permissions';
  END IF;
  IF v_qty IS NULL OR v_qty <= 0 THEN RAISE EXCEPTION 'Quantity must be > 0'; END IF;

  IF v_dept IS NOT NULL AND v_dept <> 'production' THEN RAISE EXCEPTION 'Quality Control issues to Production only'; END IF;
  IF v_to_user IS NOT NULL THEN
    IF v_dept IS NULL THEN RAISE EXCEPTION 'Pick the department the person belongs to'; END IF;
    IF NOT public._issue_department_member(v_to_user, v_dept) THEN RAISE EXCEPTION 'That person is not in Production'; END IF;
  END IF;
  IF v_dept IS NOT NULL THEN
    v_reason := 'Issued to Production'
                || COALESCE(' — ' || (SELECT COALESCE(NULLIF(full_name, ''), email) FROM profiles WHERE id = v_to_user), '')
                || CASE WHEN v_reason = '' THEN '' ELSE ': ' || v_reason END;
  END IF;
  IF v_reason = '' THEN RAISE EXCEPTION 'Say what it was used for'; END IF;

  -- Isolation (2026-12-04): what was issued to me (or to nobody by name)
  -- and confirmed, less what I used. Admin / Store: everyone's, as before.
  v_available := COALESCE((SELECT SUM(quantity) FROM qc_store_receipts
                            WHERE material_id = v_material AND status = 'confirmed'
                              AND (v_all OR issued_to_user IS NULL OR issued_to_user = v_uid)), 0)
               - COALESCE((SELECT SUM(quantity) FROM qc_store_usage
                            WHERE material_id = v_material AND NOT test_cleared
                              AND (v_all OR used_by = v_uid)), 0);
  IF v_qty > v_available THEN
    RAISE EXCEPTION 'Only % % of % available to you in Quality Control', v_available, v_m.unit, v_m.name;
  END IF;

  INSERT INTO qc_store_usage(factory_id, material_id, quantity, reason, used_by, client_ref, issued_to_department, issued_to_user)
  VALUES (v_m.factory_id, v_material, v_qty, v_reason, v_uid, v_client, v_dept, v_to_user)
  RETURNING id INTO v_id;
  INSERT INTO audit_logs(user_id, factory_id, action, entity, entity_id, new_value)
  VALUES (v_uid, v_m.factory_id, CASE WHEN v_dept IS NULL THEN 'qc_record_store_usage' ELSE 'qc_issue_to_production' END,
          'qc_store_usage', v_id::text,
          jsonb_build_object('material_id', v_material, 'quantity', v_qty, 'reason', v_reason,
                             'issued_to_department', v_dept, 'issued_to_user', v_to_user,
                             'available_after', v_available - v_qty));
  RETURN jsonb_build_object('id', v_id, 'available', v_available - v_qty);
END;
$$;
REVOKE ALL ON FUNCTION public.qc_record_store_usage(jsonb) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.qc_record_store_usage(jsonb) TO authenticated;

-- ---------------------------------------------------------------- Production
-- As 20261031200000, only the issues named to me (or to nobody).
CREATE OR REPLACE FUNCTION public.production_store_issues(p_factory uuid, p_from date, p_to date)
RETURNS TABLE(id uuid, issued_at timestamptz, material text, unit text, quantity numeric,
              issued_by text, received_by text, reference text, reason text)
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public AS $$
#variable_conflict use_column
BEGIN
  IF NOT (public.has_permission(auth.uid(), 'production'::module_key, 'view'::action_key)
       OR public.has_permission(auth.uid(), 'raw-materials'::module_key, 'view'::action_key)) THEN
    RAISE EXCEPTION 'Insufficient permissions';
  END IF;
  IF p_from IS NULL OR p_to IS NULL OR p_to < p_from THEN RAISE EXCEPTION 'Choose a valid date range'; END IF;
  IF p_to - p_from > 366 THEN RAISE EXCEPTION 'Choose a range of at most one year'; END IF;
  RETURN QUERY
  SELECT m.id, m.created_at, rm.name::text, rm.unit::text, m.quantity,
         COALESCE(NULLIF(ib.full_name, ''), ib.email)::text,
         COALESCE(NULLIF(rb.full_name, ''), rb.email)::text,
         m.reference, m.reason
    FROM raw_material_movements m
    JOIN raw_materials rm ON rm.id = m.material_id
    LEFT JOIN profiles ib ON ib.id = m.user_id
    LEFT JOIN profiles rb ON rb.id = m.issued_to_user
   WHERE m.factory_id = p_factory
     AND m.issued_to_department = 'production'
     AND public._issue_is_mine(m.issued_to_user)
     AND (m.created_at AT TIME ZONE 'Africa/Lagos')::date BETWEEN p_from AND p_to
   ORDER BY m.created_at DESC;
END;
$$;
REVOKE ALL ON FUNCTION public.production_store_issues(uuid, date, date) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.production_store_issues(uuid, date, date) TO authenticated;

-- Process Material lines: before 5 Dec everyone in Production sees them (the
-- shared chain); from 5 Dec only the PM who made them (and Admin / Store).
DROP POLICY IF EXISTS "production material reports mine" ON public.production_material_reports;
CREATE POLICY "production material reports mine" ON public.production_material_reports AS RESTRICTIVE
  FOR SELECT TO authenticated
  USING (report_date < public._pm_isolation_from()
         OR created_by = auth.uid()
         OR public._sees_all_issues(auth.uid()));

-- Only the PM whose line it is (or Admin / Store) changes a line from 5 Dec.
CREATE OR REPLACE FUNCTION public._pm_line_owner_only()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
BEGIN
  -- The chain's own opening updates run inside the save of a line of the
  -- same PM (pg_trigger_depth() > 1).
  IF pg_trigger_depth() > 1 OR auth.uid() IS NULL THEN RETURN NEW; END IF;
  IF OLD.report_date >= public._pm_isolation_from()
     AND OLD.created_by IS DISTINCT FROM auth.uid()
     AND NOT public._sees_all_issues(auth.uid()) THEN
    RAISE EXCEPTION 'This line is %''s -- only they change it', COALESCE(OLD.created_by_name, 'another PM');
  END IF;
  RETURN NEW;
END;
$$;
DROP TRIGGER IF EXISTS trg_pm_line_owner_only ON public.production_material_reports;
CREATE TRIGGER trg_pm_line_owner_only BEFORE UPDATE ON public.production_material_reports
  FOR EACH ROW EXECUTE FUNCTION public._pm_line_owner_only();

-- The chain (as 20261110240000), walked within one scope: the shared lines
-- before 5 Dec, or one PM's own lines from 5 Dec.
CREATE OR REPLACE FUNCTION public._pm_rechain_scope(p_factory uuid, p_material uuid, p_product uuid, p_name text,
                                                    p_changed uuid, p_old_balance numeric,
                                                    p_own boolean, p_owner uuid)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE
  r record;
  v_prev numeric;
  v_was numeric;
  v_first boolean := true;
  v_linked boolean;
  v_downstream boolean := false;
  v_from date := public._pm_isolation_from();
BEGIN
  FOR r IN
    SELECT id, report_date, opening, qty_in, qty_used, replaced, material_name
      FROM production_material_reports
     WHERE factory_id = p_factory
       AND CASE WHEN p_material IS NOT NULL THEN material_id = p_material
                WHEN p_product IS NOT NULL THEN product_id = p_product
                ELSE material_id IS NULL AND product_id IS NULL AND material_name = p_name END
       AND CASE WHEN p_own THEN report_date >= v_from AND created_by IS NOT DISTINCT FROM p_owner
                ELSE report_date < v_from END
     ORDER BY report_date, created_at, id
     FOR UPDATE
  LOOP
    v_linked := v_was IS NOT NULL AND r.opening = v_was;
    v_downstream := r.id = p_changed OR (v_downstream AND v_linked);
    IF r.id IS DISTINCT FROM p_changed THEN
      v_was := r.opening + r.qty_in - r.qty_used + r.replaced;
    ELSIF p_old_balance IS NOT NULL THEN
      v_was := p_old_balance;
    END IF;

    IF NOT v_first AND r.opening IS DISTINCT FROM v_prev THEN
      IF v_prev + r.qty_in - r.qty_used + r.replaced >= 0 THEN
        UPDATE production_material_reports SET opening = v_prev, updated_at = now() WHERE id = r.id;
        r.opening := v_prev;
      ELSIF v_downstream AND v_linked THEN
        RAISE EXCEPTION '% on % would end below 0 (opening % + in % - used %) -- change that day too',
          r.material_name, to_char(r.report_date, 'DD Mon YYYY'), trim_scale(v_prev), trim_scale(r.qty_in),
          trim_scale(r.qty_used);
      END IF;
    END IF;
    v_prev := r.opening + r.qty_in - r.qty_used + r.replaced;
    v_first := false;
  END LOOP;
END;
$$;
REVOKE ALL ON FUNCTION public._pm_rechain_scope(uuid, uuid, uuid, text, uuid, numeric, boolean, uuid) FROM PUBLIC, anon, authenticated;

-- Same entry points as before: the scope is the saved line's.
CREATE OR REPLACE FUNCTION public._pm_rechain(p_factory uuid, p_material uuid, p_product uuid, p_name text,
                                              p_changed uuid, p_old_balance numeric)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE
  v_line production_material_reports%ROWTYPE;
  o record;
BEGIN
  SELECT * INTO v_line FROM production_material_reports WHERE id = p_changed;
  IF FOUND THEN
    PERFORM public._pm_rechain_scope(p_factory, p_material, p_product, p_name, p_changed, p_old_balance,
                                     v_line.report_date >= public._pm_isolation_from(), v_line.created_by);
    RETURN;
  END IF;
  -- No line given: every scope.
  PERFORM public._pm_rechain_scope(p_factory, p_material, p_product, p_name, NULL, NULL, false, NULL);
  FOR o IN SELECT DISTINCT created_by FROM production_material_reports
            WHERE factory_id = p_factory AND report_date >= public._pm_isolation_from()
              AND CASE WHEN p_material IS NOT NULL THEN material_id = p_material
                       WHEN p_product IS NOT NULL THEN product_id = p_product
                       ELSE material_id IS NULL AND product_id IS NULL AND material_name = p_name END
  LOOP
    PERFORM public._pm_rechain_scope(p_factory, p_material, p_product, p_name, NULL, NULL, true, o.created_by);
  END LOOP;
END;
$$;
REVOKE ALL ON FUNCTION public._pm_rechain(uuid, uuid, uuid, text, uuid, numeric) FROM PUBLIC, anon, authenticated;

-- Materials to report on (as 20261110250000), per PM: only materials issued to
-- me (or to nobody by name) or that I report on; my last line's balance (else
-- the factory's last shared one); Qty In = issues to me since that line.
-- Admin / Store: the whole factory, as before.
CREATE OR REPLACE FUNCTION public.production_material_options(p_factory uuid)
RETURNS TABLE(material_id uuid, material_name text, unit text, last_balance numeric, detail text,
              kind text, received_since numeric)
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public AS $$
DECLARE
  v_uid uuid := auth.uid();
  v_all boolean := public._sees_all_issues(auth.uid());
BEGIN
  IF NOT public.has_permission(v_uid, 'production'::module_key, 'view'::action_key) THEN
    RAISE EXCEPTION 'Insufficient permissions';
  END IF;
  RETURN QUERY
  SELECT x.id, x.name, x.unit, x.last_balance, x.detail, x.kind, x.received_since
    FROM (
      SELECT rm.id, rm.name, rm.unit,
             COALESCE(last.balance, 0) AS last_balance,
             NULLIF(concat_ws(' · ', b.name,
                              CASE WHEN rm.grams_per_piece IS NOT NULL THEN trim(to_char(rm.grams_per_piece, 'FM990.0')) || 'g' END,
                              s.name), '') AS detail,
             'material'::text AS kind,
             COALESCE((SELECT SUM(m.quantity) FROM raw_material_movements m
                        WHERE m.factory_id = p_factory
                          AND m.material_id = rm.id
                          AND m.issued_to_department = 'production'
                          AND (v_all OR m.issued_to_user IS NULL OR m.issued_to_user = v_uid)
                          AND (last.created_at IS NULL OR m.created_at > last.created_at)), 0) AS received_since,
             1 AS grp, b.name AS b_name, s.name AS s_name
        FROM raw_materials rm
        LEFT JOIN brands b ON b.id = rm.brand_id
        LEFT JOIN suppliers s ON s.id = rm.supplier_id
        LEFT JOIN LATERAL (
          SELECT q.balance, q.created_at FROM (
            -- mine first (PMs), else the factory's last line
            SELECT r.balance, r.created_at, r.report_date,
                   CASE WHEN NOT v_all AND r.created_by = v_uid THEN 0 ELSE 1 END AS pref
              FROM production_material_reports r
             WHERE r.factory_id = p_factory AND r.material_id = rm.id
               AND (v_all OR r.created_by = v_uid OR r.report_date < public._pm_isolation_from())
          ) q
          ORDER BY q.pref, q.report_date DESC, q.created_at DESC LIMIT 1) last ON true
       WHERE rm.factory_id = p_factory
         AND ((v_all AND rm.active)
              OR EXISTS (SELECT 1 FROM raw_material_movements m
                          WHERE m.factory_id = p_factory
                            AND m.material_id = rm.id
                            AND m.issued_to_department = 'production'
                            AND (v_all OR m.issued_to_user IS NULL OR m.issued_to_user = v_uid))
              OR EXISTS (SELECT 1 FROM production_material_reports r
                          WHERE r.factory_id = p_factory AND r.material_id = rm.id
                            AND (v_all OR r.created_by = v_uid)))
      UNION ALL
      SELECT p.id, p.name, p.unit,
             COALESCE(last.balance, 0),
             'Blown bottle from QC',
             'bottle'::text,
             COALESCE((SELECT SUM(t.quantity_received) FROM bottle_transfers t
                        WHERE t.product_id = p.id AND t.status IN ('received', 'discrepancy')
                          AND NOT COALESCE(t.test_cleared, false)
                          AND (last.created_at IS NULL OR t.received_at > last.created_at)), 0),
             0, NULL, NULL
        FROM products p
        LEFT JOIN LATERAL (
          SELECT q.balance, q.created_at FROM (
            SELECT r.balance, r.created_at, r.report_date,
                   CASE WHEN NOT v_all AND r.created_by = v_uid THEN 0 ELSE 1 END AS pref
              FROM production_material_reports r
             WHERE r.factory_id = p_factory AND r.product_id = p.id
               AND (v_all OR r.created_by = v_uid OR r.report_date < public._pm_isolation_from())
          ) q
          ORDER BY q.pref, q.report_date DESC, q.created_at DESC LIMIT 1) last ON true
       WHERE p.factory_id = p_factory AND p.active AND public._pm_bottle_product(p.id, p_factory)
    ) x
   ORDER BY x.grp, x.name, x.b_name NULLS LAST, x.s_name NULLS LAST;
END;
$$;
REVOKE ALL ON FUNCTION public.production_material_options(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.production_material_options(uuid) TO authenticated;

NOTIFY pgrst, 'reload schema';
