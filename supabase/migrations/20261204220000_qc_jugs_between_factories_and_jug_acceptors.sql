-- ============================================================================
-- QC moves empty jugs between Kubwa and Lugbe; Joy Oladayo (Kubwa QC)
-- accepts the jugs the Store sends to QC (Stella Dauda's from Lugbe)
-- ----------------------------------------------------------------------------
-- User (2026-12-04): "create a button in quality control page for lugbe to
-- move empty jugs to kubwa and the same thing from kubwa too, enable Joy
-- Oladayo (QC) to accept all issued jugs from lugbe store and also Stella
-- Dauda to accept"; then, with a screenshot of Joy's Received from Store
-- (NEW BLOWN JUGS, 250 Bottle, Collected By "Quality Control (department)",
-- Issued By STELLA DAUDA, "Issued to Quality Control -- from Lugbe Store"):
-- "enable joy oladayo accept it from her page in kubwa and all new blown jugs
-- send to her by stella dauda lugbe".
--
-- 1. Jugs between the factories. Quality Control › Dispenser Jug › Send Jug
--    gains a third destination next to PM and Warehouse: the other factory
--    (Kubwa <-> Lugbe; Jos not). qc_post_jugs_to_pm(..., p_dest 'factory')
--    takes the jugs with QC exactly as a PM posting does (damaged written off
--    here), numbered QFT-...; they leave this factory at once (posted_to
--    'factory', received; jug ledger QC -> outside, 'factory_transfer') and
--    arrive in the other factory's QC as consignments waiting to be accepted
--    (one per Old / New Jug, "From <factory> QC -- QFT-...",
--    qc_jug_batches.from_factory_id). Their QC accepts them as it accepts the
--    Store's (accept_qc_jugs); the ledger then books outside -> QC there, and
--    they are with QC to post on to the PM or Warehouse.
--
-- 2. Jug acceptors (qc_jug_acceptors, per person and factory). Since the
--    isolation (20261204200000) a Store issue named to one QC person is hidden
--    from the others. An acceptor sees every pending Store -> QC issue of
--    empty jugs in their factory, whoever it is named to, and may confirm or
--    reject it. Jugs an acceptor confirms for someone else are the
--    acceptor's stock (_qc_receipt_holder) -- counted in their Received from
--    Store, used / issued by them -- and leave the named person's list.
--    Jug materials: raw materials named Jug / Dispenser (not preforms, tamper
--    proofs, caps, labels or seals).
--    A jug issue to QC with no person named (e.g. Lugbe Store -> Kubwa
--    "Quality Control") is put in the name of the factory's jug acceptor when
--    it arrives (only when the factory has exactly one), so it is theirs to
--    confirm on their own page -- also across factories. The ones already
--    waiting are named the same way.
--    Set for Joy Oladayo in Kubwa (with the right to confirm Store issues and
--    the QC "Inspections" page if she lacks them). Stella Dauda (Lugbe Store)
--    keeps issuing as now; the Store's rule stays: whoever issued the stock
--    can't confirm it.
-- Audit-logged. Safe to run again.
-- ============================================================================

-- ---------------------------------------------------------------- 1. ledger
ALTER TABLE public.qc_jug_batches ADD COLUMN IF NOT EXISTS from_factory_id uuid REFERENCES public.factories(id);

ALTER TABLE public.qc_jug_batches DROP CONSTRAINT IF EXISTS qc_jug_batches_posted_to_check;
ALTER TABLE public.qc_jug_batches ADD CONSTRAINT qc_jug_batches_posted_to_check
  CHECK (posted_to IN ('pm', 'warehouse', 'factory'));

-- The latest list (20261117130000) plus 'factory_transfer'.
ALTER TABLE public.container_movements DROP CONSTRAINT IF EXISTS container_movements_source_check;
ALTER TABLE public.container_movements ADD CONSTRAINT container_movements_source_check CHECK (source IN (
  'dispatch','dispatch_reversal','sale','sale_reversal','rep_return','rep_return_cancelled',
  'sales_return','sales_return_cancelled','return','issue','lost','purchase','damaged','merge',
  'jar_sold','jar_sold_reversal','customer_return',
  'qc_accept','qc_damaged','qc_to_production','store_to_production',
  'production_release','production_release_reversal','count','qc_to_warehouse','factory_transfer'));

-- As 20261117130000, plus jugs from / to the other factory.
CREATE OR REPLACE FUNCTION public._containers_on_qc_jug_batch()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE
  v_type uuid := public._jug_type_for_kind(NEW.factory_id, NEW.jug_kind);
  v_old text := CASE WHEN TG_OP = 'INSERT' THEN 'sent' ELSE OLD.status END;
BEGIN
  IF v_type IS NULL OR NEW.status = v_old THEN RETURN NEW; END IF;
  IF v_old = 'sent' AND NEW.status IN ('accepted', 'verified', 'received') AND NOT NEW.collected THEN
    IF NEW.from_factory_id IS NOT NULL THEN
      PERFORM public._jug_move(NEW.factory_id, v_type, 'external', 'qc', NEW.quantity_accepted, 'factory_transfer',
        NEW.reference, NEW.send_notes);
    ELSE
      PERFORM public._jug_move(NEW.factory_id, v_type,
        CASE WHEN NEW.jug_return_id IS NOT NULL THEN 'warehouse' ELSE 'store' END, 'qc',
        NEW.quantity_accepted, 'qc_accept', NEW.reference);
    END IF;
  END IF;
  IF v_old IN ('sent', 'accepted') AND NEW.status IN ('verified', 'received') THEN
    PERFORM public._jug_move(NEW.factory_id, v_type, 'qc', 'external', NEW.quantity_damaged, 'qc_damaged',
      NEW.reference, NEW.damage_reason);
  END IF;
  IF NEW.status = 'received' THEN
    IF NEW.posted_to = 'warehouse' THEN
      PERFORM public._jug_move(NEW.factory_id, v_type, 'qc', 'warehouse', NEW.quantity_good, 'qc_to_warehouse',
        NEW.reference);
    ELSIF NEW.posted_to = 'factory' THEN
      PERFORM public._jug_move(NEW.factory_id, v_type, 'qc', 'external', NEW.quantity_good, 'factory_transfer',
        COALESCE(NEW.pm_posting, NEW.reference), NEW.receive_note);
    ELSE
      PERFORM public._jug_move(NEW.factory_id, v_type, 'qc', 'production', NEW.quantity_good, 'qc_to_production',
        NEW.reference);
    END IF;
  END IF;
  RETURN NEW;
END;
$$;

-- As 20261117130000, with p_dest 'factory' (the other factory's QC).
CREATE OR REPLACE FUNCTION public.qc_post_jugs_to_pm(p_factory uuid, p_damaged numeric DEFAULT 0,
                                                    p_damage_reason text DEFAULT NULL,
                                                    p_good numeric DEFAULT NULL,
                                                    p_day date DEFAULT NULL,
                                                    p_to date DEFAULT NULL,
                                                    p_dest text DEFAULT 'pm')
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE
  v_uid uuid := auth.uid();
  v_dest text := COALESCE(NULLIF(btrim(p_dest), ''), 'pm');
  v_where text;
  v_partner factories%ROWTYPE;
  v_here text;
  k record;
  v_reason text := NULLIF(btrim(COALESCE(p_damage_reason, '')), '');
  v_damaged numeric := COALESCE(p_damaged, 0);
  v_good numeric;
  v_total numeric;
  v_take_all numeric;
  v_take numeric;
  v_dmg numeric;
  v_left_dmg numeric;
  v_rest numeric;
  v_ref text;
  v_rest_ref text;
  v_n int := 0;
  v_i int;
  b record;
BEGIN
  IF v_dest NOT IN ('pm', 'warehouse', 'factory') THEN RAISE EXCEPTION 'Post the jugs to the PM, the Warehouse or the other factory'; END IF;
  IF v_dest = 'factory' THEN
    SELECT f.* INTO v_partner FROM factories f
     WHERE f.code IN ('water', 'lugbe') AND f.id <> p_factory
       AND EXISTS (SELECT 1 FROM factories x WHERE x.id = p_factory AND x.code IN ('water', 'lugbe'));
    IF v_partner.id IS NULL THEN RAISE EXCEPTION 'Jugs move between Kubwa and Lugbe only'; END IF;
    v_here := (SELECT name FROM factories WHERE id = p_factory);
  END IF;
  v_where := CASE v_dest WHEN 'pm' THEN 'the PM' WHEN 'warehouse' THEN 'the Warehouse' ELSE v_partner.name END;
  IF NOT public.has_permission(v_uid, 'goods-receiving'::module_key, 'submit'::action_key) THEN
    RAISE EXCEPTION 'Only Quality Control posts jugs to %', v_where;
  END IF;
  IF p_factory IS NULL OR NOT public._works_in_factory(v_uid, p_factory) THEN RAISE EXCEPTION 'Insufficient permissions'; END IF;
  IF v_damaged < 0 OR v_damaged <> trunc(v_damaged) THEN RAISE EXCEPTION 'Enter the whole number of damaged jugs'; END IF;
  IF v_damaged > 0 AND v_reason IS NULL THEN RAISE EXCEPTION 'Record what is wrong with the damaged jugs'; END IF;
  IF p_to < p_day THEN RAISE EXCEPTION 'The To date is before the From date'; END IF;

  PERFORM 1 FROM qc_jug_batches WHERE factory_id = p_factory AND status = 'accepted' FOR UPDATE;
  SELECT COALESCE(SUM(quantity_accepted), 0) INTO v_total
    FROM qc_jug_batches WHERE factory_id = p_factory AND status = 'accepted'
     AND (p_day IS NULL OR public._jug_day(accepted_at) BETWEEN p_day AND COALESCE(p_to, p_day));
  IF v_total <= 0 THEN
    RAISE EXCEPTION 'There are no jugs with QC to post%',
      CASE WHEN p_day IS NULL THEN '' WHEN COALESCE(p_to, p_day) = p_day THEN ' for ' || to_char(p_day, 'DD Mon YYYY')
           ELSE ' from ' || to_char(p_day, 'DD Mon YYYY') || ' to ' || to_char(p_to, 'DD Mon YYYY') END;
  END IF;

  v_good := COALESCE(p_good, v_total - v_damaged);
  IF v_good < 0 OR v_good <> trunc(v_good) THEN RAISE EXCEPTION 'Enter the whole number of good jugs to send'; END IF;
  IF v_good + v_damaged <= 0 THEN RAISE EXCEPTION 'Enter the good jugs to send to %', v_where; END IF;
  IF v_good + v_damaged > v_total THEN
    RAISE EXCEPTION 'Good (%) + damaged (%) is more than the % jugs with QC',
      trim_scale(v_good), trim_scale(v_damaged), trim_scale(v_total);
  END IF;

  v_ref := CASE v_dest WHEN 'pm' THEN 'QPM-' WHEN 'warehouse' THEN 'QWH-' ELSE 'QFT-' END
           || to_char(now() AT TIME ZONE 'Africa/Lagos', 'YYYYMMDD') || '-'
           || lpad((floor(random() * 99999))::int::text, 5, '0');
  v_take_all := v_good + v_damaged;
  v_left_dmg := v_damaged;
  FOR b IN SELECT * FROM qc_jug_batches
            WHERE factory_id = p_factory AND status = 'accepted'
              AND (p_day IS NULL OR public._jug_day(accepted_at) BETWEEN p_day AND COALESCE(p_to, p_day))
            ORDER BY accepted_at, reference LOOP
    EXIT WHEN v_take_all <= 0;
    v_take := LEAST(v_take_all, b.quantity_accepted);
    v_rest := b.quantity_accepted - v_take;
    v_take_all := v_take_all - v_take;
    v_dmg := LEAST(v_left_dmg, v_take);
    v_left_dmg := v_left_dmg - v_dmg;

    IF v_rest > 0 THEN
      v_i := 1;
      LOOP
        v_rest_ref := b.reference || '-R' || v_i;
        EXIT WHEN NOT EXISTS (SELECT 1 FROM qc_jug_batches WHERE reference = v_rest_ref);
        v_i := v_i + 1;
      END LOOP;
      INSERT INTO qc_jug_batches (factory_id, reference, jug_kind, quantity_sent, send_notes, sent_by, sent_at,
                                  status, quantity_accepted, accept_note, accepted_by, accepted_at,
                                  collected, from_type, from_id)
      VALUES (b.factory_id, v_rest_ref, b.jug_kind, v_rest, b.send_notes, b.sent_by, b.sent_at,
              'accepted', v_rest, concat_ws(' · ', b.accept_note, 'Not yet posted from ' || b.reference),
              b.accepted_by, b.accepted_at,
              true, b.from_type, b.from_id);
      UPDATE qc_jug_batches SET quantity_accepted = v_take WHERE id = b.id;
    END IF;

    UPDATE qc_jug_batches
       SET status = 'verified', quantity_good = v_take - v_dmg, quantity_damaged = v_dmg,
           damage_reason = CASE WHEN v_dmg > 0 THEN v_reason END,
           verified_by = v_uid, verified_at = now(), pm_posting = v_ref, posted_to = v_dest
     WHERE id = b.id;
    v_n := v_n + 1;
  END LOOP;

  -- The other factory: gone from here at once (jug ledger QC -> outside),
  -- and waiting there for their QC to accept, like a Store consignment.
  IF v_dest = 'factory' THEN
    UPDATE qc_jug_batches SET status = 'received', received_by = v_uid, received_at = now(),
           receive_note = 'Sent to ' || v_partner.name || ' QC'
     WHERE factory_id = p_factory AND pm_posting = v_ref AND status = 'verified' AND quantity_good > 0;
    FOR k IN SELECT jug_kind, SUM(quantity_good) AS q FROM qc_jug_batches
              WHERE factory_id = p_factory AND pm_posting = v_ref
              GROUP BY jug_kind HAVING SUM(quantity_good) > 0 LOOP
      INSERT INTO qc_jug_batches (factory_id, reference, jug_kind, quantity_sent, send_notes, sent_by, from_factory_id)
      VALUES (v_partner.id, v_ref || '-' || upper(k.jug_kind), k.jug_kind, k.q,
              'From ' || v_here || ' QC -- ' || v_ref, v_uid, p_factory);
    END LOOP;
  END IF;

  INSERT INTO audit_logs(user_id, factory_id, action, entity, entity_id, new_value)
  VALUES (v_uid, p_factory, CASE v_dest WHEN 'pm' THEN 'qc_post_jugs_to_pm' WHEN 'warehouse' THEN 'qc_post_jugs_to_warehouse' ELSE 'qc_send_jugs_to_factory' END,
          'qc_jug_batches', v_ref,
          jsonb_build_object('destination', v_dest, 'to_factory', v_partner.code, 'day', p_day, 'to', p_to, 'with_qc', v_total, 'good', v_good,
                             'damaged', v_damaged, 'kept_at_qc', v_total - v_good - v_damaged,
                             'reason', v_reason, 'consignments', v_n));
  RETURN jsonb_build_object('reference', v_ref, 'destination', v_dest, 'to_factory', v_partner.name, 'total', v_good + v_damaged,
                            'good', v_good, 'damaged', v_damaged, 'kept', v_total - v_good - v_damaged,
                            'consignments', v_n);
END;
$$;
REVOKE ALL ON FUNCTION public.qc_post_jugs_to_pm(uuid, numeric, text, numeric, date, date, text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.qc_post_jugs_to_pm(uuid, numeric, text, numeric, date, date, text) TO authenticated;

-- ---------------------------------------------------------------- 2. jug acceptors
CREATE TABLE IF NOT EXISTS public.qc_jug_acceptors (
  user_id uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  factory_id uuid NOT NULL REFERENCES public.factories(id) ON DELETE CASCADE,
  granted_at timestamptz NOT NULL DEFAULT now(),
  PRIMARY KEY (user_id, factory_id)
);
ALTER TABLE public.qc_jug_acceptors ENABLE ROW LEVEL SECURITY;
GRANT SELECT ON public.qc_jug_acceptors TO authenticated;
GRANT ALL ON public.qc_jug_acceptors TO service_role;
DROP POLICY IF EXISTS "qc jug acceptors read" ON public.qc_jug_acceptors;
CREATE POLICY "qc jug acceptors read" ON public.qc_jug_acceptors FOR SELECT TO authenticated USING (true);

CREATE OR REPLACE FUNCTION public._is_jug_material(p_material uuid)
RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public AS $$
  SELECT EXISTS (SELECT 1 FROM raw_materials
                  WHERE id = p_material AND name ~* '(jug|dispenser)'
                    AND name !~* '(preform|tamper|cap|label|seal|sticker|shrink|handle)');
$$;
REVOKE ALL ON FUNCTION public._is_jug_material(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public._is_jug_material(uuid) TO authenticated;

CREATE OR REPLACE FUNCTION public._qc_jug_acceptor(p_user uuid, p_factory uuid)
RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public AS $$
  SELECT p_user IS NOT NULL
     AND EXISTS (SELECT 1 FROM qc_jug_acceptors WHERE user_id = p_user AND factory_id = p_factory);
$$;
REVOKE ALL ON FUNCTION public._qc_jug_acceptor(uuid, uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public._qc_jug_acceptor(uuid, uuid) TO authenticated;

-- Whose QC stock a receipt is: the person it is named to -- unless a jug
-- acceptor confirmed it for them, then the acceptor's. NULL = nobody named.
CREATE OR REPLACE FUNCTION public._qc_receipt_holder(p_to uuid, p_confirmed_by uuid)
RETURNS uuid LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public AS $$
  SELECT CASE WHEN p_to IS NULL THEN NULL
              WHEN p_confirmed_by IS NOT NULL AND p_confirmed_by <> p_to
                   AND EXISTS (SELECT 1 FROM qc_jug_acceptors WHERE user_id = p_confirmed_by)
                   AND NOT public._sees_all_issues(p_confirmed_by) THEN p_confirmed_by
              ELSE p_to END;
$$;
REVOKE ALL ON FUNCTION public._qc_receipt_holder(uuid, uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public._qc_receipt_holder(uuid, uuid) TO authenticated;

DROP POLICY IF EXISTS "qc store receipts mine" ON public.qc_store_receipts;
CREATE POLICY "qc store receipts mine" ON public.qc_store_receipts AS RESTRICTIVE FOR SELECT TO authenticated
  USING (public._issue_is_mine(public._qc_receipt_holder(issued_to_user, confirmed_by))
         OR (status = 'pending' AND public._qc_jug_acceptor(auth.uid(), factory_id)
             AND public._is_jug_material(material_id)));

-- As 20261204200000, plus jug acceptors on jug issues.
CREATE OR REPLACE FUNCTION public._qc_receipt_named_only()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
BEGIN
  IF NEW.status IS DISTINCT FROM OLD.status AND NEW.status IN ('confirmed', 'rejected')
     AND OLD.issued_to_user IS NOT NULL
     AND auth.uid() IS NOT NULL
     AND auth.uid() <> OLD.issued_to_user
     AND NOT public._sees_all_issues(auth.uid())
     AND NOT (public._qc_jug_acceptor(auth.uid(), OLD.factory_id) AND public._is_jug_material(OLD.material_id)) THEN
    RAISE EXCEPTION 'This stock was issued to %; only they can confirm or reject it',
      COALESCE((SELECT COALESCE(NULLIF(full_name, ''), email) FROM profiles WHERE id = OLD.issued_to_user), 'someone else');
  END IF;
  RETURN NEW;
END;
$$;

-- Unnamed jug issues go to the factory's jug acceptor.
CREATE OR REPLACE FUNCTION public._qc_receipt_name_jug_acceptor()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE v_one uuid;
BEGIN
  IF NEW.issued_to_user IS NULL AND public._is_jug_material(NEW.material_id) THEN
    SELECT CASE WHEN count(*) = 1 THEN min(user_id::text)::uuid END INTO v_one
      FROM qc_jug_acceptors WHERE factory_id = NEW.factory_id;
    NEW.issued_to_user := v_one;
  END IF;
  RETURN NEW;
END;
$$;
DROP TRIGGER IF EXISTS trg_qc_receipt_name_jug_acceptor ON public.qc_store_receipts;
CREATE TRIGGER trg_qc_receipt_name_jug_acceptor BEFORE INSERT ON public.qc_store_receipts
  FOR EACH ROW EXECUTE FUNCTION public._qc_receipt_name_jug_acceptor();

-- As 20261204200000; what is available is what I hold.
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

  -- What I hold (issued to me, to nobody, or jugs I accepted for someone
  -- else -- _qc_receipt_holder), confirmed, less what I used. Admin / Store: everyone's, as before.
  v_available := COALESCE((SELECT SUM(quantity) FROM qc_store_receipts
                            WHERE material_id = v_material AND status = 'confirmed'
                              AND (v_all OR public._qc_receipt_holder(issued_to_user, confirmed_by) IS NULL
                                   OR public._qc_receipt_holder(issued_to_user, confirmed_by) = v_uid)), 0)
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

-- ---------------------------------------------------------------- Joy and Stella
DO $$
DECLARE
  v_f uuid := (SELECT id FROM factories WHERE code = 'water');
  v_p record;
  v_named int;
  v_n int;
  v_user uuid;
  v_name text;
  v_status text;
BEGIN
  IF v_f IS NULL THEN RAISE NOTICE 'Skipped: no Kubwa factory'; RETURN; END IF;
  FOR v_p IN SELECT * FROM (VALUES ('Joy Oladayo', 'joy', 'oladayo')) AS t(label, a, b) LOOP
    SELECT count(*) INTO v_n FROM profiles
     WHERE (COALESCE(full_name, '') || ' ' || COALESCE(email, '')) ~* v_p.a
       AND (COALESCE(full_name, '') || ' ' || COALESCE(email, '')) ~* v_p.b;
    IF v_n <> 1 THEN
      RAISE NOTICE 'Skipped %: % accounts match (%) -- nothing changed', v_p.label, v_n,
        COALESCE((SELECT string_agg(format('%s <%s>', full_name, email), '; ') FROM profiles
                   WHERE (COALESCE(full_name, '') || ' ' || COALESCE(email, '')) ~* v_p.a
                     AND (COALESCE(full_name, '') || ' ' || COALESCE(email, '')) ~* v_p.b), 'none');
      CONTINUE;
    END IF;
    SELECT id, COALESCE(NULLIF(full_name, ''), email), status INTO v_user, v_name, v_status FROM profiles
     WHERE (COALESCE(full_name, '') || ' ' || COALESCE(email, '')) ~* v_p.a
       AND (COALESCE(full_name, '') || ' ' || COALESCE(email, '')) ~* v_p.b;

    INSERT INTO qc_jug_acceptors(user_id, factory_id) VALUES (v_user, v_f) ON CONFLICT DO NOTHING;

    IF NOT public.has_permission(v_user, 'goods-receiving'::module_key, 'submit'::action_key) THEN
      INSERT INTO permission_overrides (user_id, module, action, granted)
      SELECT v_user, 'goods-receiving'::module_key, a::action_key, true
        FROM unnest(ARRAY['view', 'submit']) AS a
      ON CONFLICT (user_id, module, action) DO UPDATE SET granted = true, granted_at = now();
      INSERT INTO user_page_access (user_id, page_id, granted)
      VALUES (v_user, 'Quality Control › Inspections', true)
      ON CONFLICT (user_id, page_id) DO UPDATE SET granted = true, granted_at = now();
    END IF;

    -- The jug issues already waiting with no name (Stella's NEW BLOWN JUGS).
    UPDATE qc_store_receipts SET issued_to_user = v_user
     WHERE factory_id = v_f AND status = 'pending' AND issued_to_user IS NULL
       AND public._is_jug_material(material_id);
    GET DIAGNOSTICS v_named = ROW_COUNT;

    INSERT INTO audit_logs(user_id, factory_id, action, entity, entity_id, new_value)
    VALUES (auth.uid(), v_f, 'qc_jug_acceptor', 'qc_jug_acceptors', v_user::text,
            jsonb_build_object('who', v_name, 'waiting_issues_named', v_named,
                               'reason', 'Accepts the jugs the Store sends to Kubwa QC, Stella''s from Lugbe included (user, 2026-12-04)'));
    RAISE NOTICE '%: accepts the jugs sent to Kubwa QC; % waiting issue(s) now in her name%', v_name, v_named,
      CASE WHEN v_status IS DISTINCT FROM 'active' THEN ' (account is "' || COALESCE(v_status, '?') || '" -- approve it to sign in)' ELSE '' END;
  END LOOP;
END $$;

NOTIFY pgrst, 'reload schema';
