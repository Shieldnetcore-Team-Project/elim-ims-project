-- ============================================================================
-- Jos Factory: its own Store, Production, Sales and Accounting module
-- ----------------------------------------------------------------------------
-- User (2026-11-29): add Jos as the third factory (after Kubwa and Lugbe) with
-- four connected departments: STORE -> PRODUCTION -> STORE -> SALES ->
-- ACCOUNTING. Only the Chairman and Admin (is_factory_switcher) open every
-- factory; anyone else needs Jos as their home factory / an Admin's factory
-- grant AND a per-department grant made on Jos › Settings.
--
-- Architecture (audited 2026-11-29): one shared Supabase database; every
-- table is separated by factory_id, but the existing tables' RLS is NOT
-- factory-scoped. A separate database instance per factory is not possible
-- on this project (single Supabase project, migrations go in through the SQL
-- Editor). Jos therefore gets its own jos_* tables in the shared database:
--   * every row carries factory_id, and RLS on every jos_* table checks
--     the reader may open THAT factory and THAT department (jos_can), so a
--     changed id or parameter never reaches another factory's rows;
--   * authenticated users get SELECT only. Every write goes through a
--     SECURITY DEFINER function below that checks access, validates stock
--     under a per-item lock, writes the stock ledger and the audit log;
--   * nothing is updated in place or deleted: mistakes are corrected with
--     reversals (sales void, payment / expense reversal) or approved stock
--     adjustments;
--   * stock is a ledger (jos_stock_movements): balance = SUM(qty) per item
--     and location ('store' or 'production'), so opening/closing figures for
--     any period come from the same rows;
--   * idempotency: sales take a client_ref (unique per factory) so a double
--     click or retry never deducts stock twice.
-- Kubwa and Lugbe tables, functions and records are not touched. Jos starts
-- with no stock and no transactions (no dummy data); only the company
-- settings row (letterhead) and expense category names are copied from Kubwa.
-- Safe to run again.
-- ============================================================================

-- 1. The factory -------------------------------------------------------------
INSERT INTO public.factories (code, name)
VALUES ('jos', 'Jos Factory')
ON CONFLICT (code) DO UPDATE SET name = EXCLUDED.name;

CREATE OR REPLACE FUNCTION public.jos_factory_id()
RETURNS uuid LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public AS $$
  SELECT id FROM public.factories WHERE code = 'jos';
$$;
GRANT EXECUTE ON FUNCTION public.jos_factory_id() TO authenticated;

-- Company details for letterheads/reports, as Lugbe got (20261121140000).
DO $$
DECLARE v_src uuid; v_dst uuid;
BEGIN
  v_src := (SELECT id FROM public.factories WHERE code = 'water');
  v_dst := (SELECT id FROM public.factories WHERE code = 'jos');
  IF v_src IS NOT NULL AND v_dst IS NOT NULL
     AND NOT EXISTS (SELECT 1 FROM public.settings WHERE factory_id = v_dst) THEN
    INSERT INTO public.settings
    SELECT (jsonb_populate_record(NULL::public.settings, to_jsonb(r) || jsonb_build_object(
      'id', gen_random_uuid(), 'factory_id', v_dst,
      'created_at', now(), 'updated_at', now()))).*
    FROM public.settings r WHERE r.factory_id = v_src;
  END IF;
END $$;

-- 2. Department access -------------------------------------------------------
CREATE TABLE IF NOT EXISTS public.jos_dept_access (
  user_id uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  factory_id uuid NOT NULL REFERENCES public.factories(id) ON DELETE CASCADE,
  department text NOT NULL CHECK (department IN ('store','production','sales','accounting')),
  can_write boolean NOT NULL DEFAULT true,
  granted_by uuid REFERENCES auth.users(id),
  granted_at timestamptz NOT NULL DEFAULT now(),
  PRIMARY KEY (user_id, factory_id, department)
);
ALTER TABLE public.jos_dept_access ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.jos_dept_access FROM anon, authenticated;
GRANT SELECT ON public.jos_dept_access TO authenticated;
GRANT ALL ON public.jos_dept_access TO service_role;

-- May the user open this factory at all (home factory, Admin grant, or
-- Chairman/Admin)?
CREATE OR REPLACE FUNCTION public.jos_opens_factory(_uid uuid, _factory uuid)
RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public AS $$
  SELECT _uid IS NOT NULL AND _factory IS NOT NULL AND (
    public.is_factory_switcher(_uid)
    OR EXISTS (SELECT 1 FROM profiles p WHERE p.id = _uid AND p.active_factory_id = _factory
                 AND COALESCE(p.status, 'active') = 'active')
    OR EXISTS (SELECT 1 FROM factory_access a WHERE a.user_id = _uid AND a.factory_id = _factory)
  );
$$;

-- The one access check every Jos table and function uses. _dept NULL = any
-- department (Overview). _write = may post, not just read.
CREATE OR REPLACE FUNCTION public.jos_can(_uid uuid, _factory uuid, _dept text, _write boolean DEFAULT false)
RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public AS $$
  SELECT _uid IS NOT NULL
     AND _factory IS NOT NULL
     AND _factory = public.jos_factory_id()
     AND (
       public.is_factory_switcher(_uid)
       OR (public.jos_opens_factory(_uid, _factory)
           AND EXISTS (SELECT 1 FROM jos_dept_access d
                        WHERE d.user_id = _uid AND d.factory_id = _factory
                          AND (_dept IS NULL OR d.department = _dept)
                          AND (NOT _write OR d.can_write)))
     );
$$;
-- Any of several departments may read.
CREATE OR REPLACE FUNCTION public.jos_can_any(_uid uuid, _factory uuid, _depts text[])
RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public AS $$
  SELECT EXISTS (SELECT 1 FROM unnest(_depts) d WHERE public.jos_can(_uid, _factory, d, false));
$$;
REVOKE ALL ON FUNCTION public.jos_opens_factory(uuid, uuid) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.jos_can(uuid, uuid, text, boolean) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.jos_can_any(uuid, uuid, text[]) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.jos_opens_factory(uuid, uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.jos_can(uuid, uuid, text, boolean) TO authenticated;
GRANT EXECUTE ON FUNCTION public.jos_can_any(uuid, uuid, text[]) TO authenticated;

DROP POLICY IF EXISTS "jos dept access read" ON public.jos_dept_access;
CREATE POLICY "jos dept access read" ON public.jos_dept_access FOR SELECT TO authenticated
  USING (user_id = auth.uid() OR public.is_factory_switcher(auth.uid()));

-- What the signed-in user may do in Jos (drives the Jos sidebar).
CREATE OR REPLACE FUNCTION public.jos_my_access()
RETURNS TABLE (department text, can_write boolean)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public AS $$
  SELECT d, true FROM unnest(ARRAY['store','production','sales','accounting']) d
   WHERE public.is_factory_switcher(auth.uid())
  UNION ALL
  SELECT a.department, a.can_write FROM jos_dept_access a
   WHERE a.user_id = auth.uid() AND a.factory_id = public.jos_factory_id()
     AND NOT public.is_factory_switcher(auth.uid())
     AND public.jos_opens_factory(auth.uid(), a.factory_id);
$$;
GRANT EXECUTE ON FUNCTION public.jos_my_access() TO authenticated;

-- Chairman / Admin grant or remove a department. Granting also lets the
-- account open Jos (factory_access) when Jos isn't its home factory.
CREATE OR REPLACE FUNCTION public.jos_set_dept_access(_user_id uuid, _department text, _granted boolean, _can_write boolean DEFAULT true)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE v_f uuid := public.jos_factory_id(); v_old jsonb;
BEGIN
  IF NOT public.is_factory_switcher(auth.uid()) THEN
    RAISE EXCEPTION 'Only the Chairman or Admin can change Jos access';
  END IF;
  IF _department NOT IN ('store','production','sales','accounting') THEN
    RAISE EXCEPTION 'Unknown department %', _department;
  END IF;
  v_old := (SELECT to_jsonb(d) FROM jos_dept_access d
             WHERE user_id = _user_id AND factory_id = v_f AND department = _department);
  IF _granted THEN
    INSERT INTO jos_dept_access (user_id, factory_id, department, can_write, granted_by)
    VALUES (_user_id, v_f, _department, COALESCE(_can_write, true), auth.uid())
    ON CONFLICT (user_id, factory_id, department)
      DO UPDATE SET can_write = EXCLUDED.can_write, granted_by = EXCLUDED.granted_by, granted_at = now();
    IF NOT EXISTS (SELECT 1 FROM profiles WHERE id = _user_id AND active_factory_id = v_f) THEN
      INSERT INTO factory_access (user_id, factory_id, granted_by)
      VALUES (_user_id, v_f, auth.uid()) ON CONFLICT DO NOTHING;
    END IF;
  ELSE
    DELETE FROM jos_dept_access WHERE user_id = _user_id AND factory_id = v_f AND department = _department;
  END IF;
  INSERT INTO audit_logs (user_id, factory_id, action, entity, entity_id, old_value, new_value)
  VALUES (auth.uid(), v_f, CASE WHEN _granted THEN 'jos_grant' ELSE 'jos_revoke' END,
          'jos_dept_access', _user_id::text, v_old,
          jsonb_build_object('department', _department, 'granted', _granted, 'can_write', _can_write));
END;
$$;
REVOKE ALL ON FUNCTION public.jos_set_dept_access(uuid, text, boolean, boolean) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.jos_set_dept_access(uuid, text, boolean, boolean) TO authenticated;

-- Accounts the Admin can grant (Jos › Settings).
CREATE OR REPLACE FUNCTION public.jos_access_list()
RETURNS TABLE (user_id uuid, full_name text, email text, home_factory text, departments jsonb)
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public AS $$
#variable_conflict use_column
BEGIN
  IF NOT public.is_factory_switcher(auth.uid()) THEN
    RAISE EXCEPTION 'Only the Chairman or Admin can view Jos access';
  END IF;
  RETURN QUERY
  SELECT p.id, p.full_name, p.email, f.name,
         COALESCE((SELECT jsonb_object_agg(d.department, d.can_write) FROM jos_dept_access d
                    WHERE d.user_id = p.id AND d.factory_id = public.jos_factory_id()), '{}'::jsonb)
    FROM profiles p LEFT JOIN factories f ON f.id = p.active_factory_id
   WHERE COALESCE(p.status, 'active') = 'active'
   ORDER BY p.full_name NULLS LAST;
END;
$$;
GRANT EXECUTE ON FUNCTION public.jos_access_list() TO authenticated;

-- 3. Reference numbers -------------------------------------------------------
CREATE TABLE IF NOT EXISTS public.jos_ref_counters (
  factory_id uuid NOT NULL REFERENCES public.factories(id),
  prefix text NOT NULL,
  yr int NOT NULL,
  last_no int NOT NULL DEFAULT 0,
  PRIMARY KEY (factory_id, prefix, yr)
);
ALTER TABLE public.jos_ref_counters ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.jos_ref_counters FROM anon, authenticated;

CREATE OR REPLACE FUNCTION public.jos_next_ref(_factory uuid, _prefix text)
RETURNS text LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE v_no int; v_yr int := extract(year FROM now())::int;
BEGIN
  INSERT INTO jos_ref_counters (factory_id, prefix, yr, last_no) VALUES (_factory, _prefix, v_yr, 1)
  ON CONFLICT (factory_id, prefix, yr) DO UPDATE SET last_no = jos_ref_counters.last_no + 1
  RETURNING last_no INTO v_no;
  RETURN 'JOS-' || _prefix || '-' || v_yr || '-' || lpad(v_no::text, 5, '0');
END;
$$;
REVOKE ALL ON FUNCTION public.jos_next_ref(uuid, text) FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION public.jos_audit(_factory uuid, _dept text, _action text, _entity text, _id uuid, _ref text, _new jsonb, _old jsonb DEFAULT NULL)
RETURNS void LANGUAGE sql SECURITY DEFINER SET search_path = public AS $$
  INSERT INTO audit_logs (user_id, factory_id, action, entity, entity_id, old_value, new_value)
  VALUES (auth.uid(), _factory, _action, _entity, _id::text, _old,
          COALESCE(_new, '{}'::jsonb) || jsonb_build_object('department', _dept, 'ref', _ref));
$$;
REVOKE ALL ON FUNCTION public.jos_audit(uuid, text, text, text, uuid, text, jsonb, jsonb) FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION public.jos_require(_factory uuid, _dept text, _write boolean DEFAULT true)
RETURNS void LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public AS $$
BEGIN
  IF NOT public.jos_can(auth.uid(), _factory, _dept, _write) THEN
    RAISE EXCEPTION 'You do not have % access to Jos %', CASE WHEN _write THEN 'posting' ELSE 'read' END, _dept
      USING ERRCODE = '42501';
  END IF;
END;
$$;
REVOKE ALL ON FUNCTION public.jos_require(uuid, text, boolean) FROM PUBLIC, anon, authenticated;

-- 4. Items and the stock ledger ----------------------------------------------
CREATE TABLE IF NOT EXISTS public.jos_items (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  factory_id uuid NOT NULL REFERENCES public.factories(id),
  kind text NOT NULL CHECK (kind IN ('raw','packaging','finished')),
  name text NOT NULL CHECK (length(trim(name)) > 0),
  unit text NOT NULL DEFAULT 'Piece',
  unit_cost numeric(14,2) NOT NULL DEFAULT 0 CHECK (unit_cost >= 0),
  selling_price numeric(14,2) NOT NULL DEFAULT 0 CHECK (selling_price >= 0),
  reorder_level numeric(14,3) NOT NULL DEFAULT 0 CHECK (reorder_level >= 0),
  active boolean NOT NULL DEFAULT true,
  created_by uuid REFERENCES auth.users(id),
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now()
);
CREATE UNIQUE INDEX IF NOT EXISTS jos_items_name_uq ON public.jos_items (factory_id, kind, lower(trim(name)));

CREATE TABLE IF NOT EXISTS public.jos_stock_movements (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  factory_id uuid NOT NULL REFERENCES public.factories(id),
  ref text NOT NULL,
  movement_date date NOT NULL DEFAULT current_date,
  item_id uuid NOT NULL REFERENCES public.jos_items(id),
  location text NOT NULL CHECK (location IN ('store','production')),
  qty numeric(14,3) NOT NULL CHECK (qty <> 0),
  unit_cost numeric(14,2) NOT NULL DEFAULT 0,
  movement_type text NOT NULL CHECK (movement_type IN (
    'receipt','issue','material_return','consumption','production_output',
    'finished_transfer','adjustment','transfer_out','sale','sale_void','sales_return')),
  doc_type text NOT NULL,
  doc_id uuid NOT NULL,
  party text,
  note text,
  created_by uuid REFERENCES auth.users(id),
  created_at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS jos_moves_item_idx ON public.jos_stock_movements (factory_id, item_id, location);
CREATE INDEX IF NOT EXISTS jos_moves_date_idx ON public.jos_stock_movements (factory_id, movement_date);
CREATE INDEX IF NOT EXISTS jos_moves_doc_idx ON public.jos_stock_movements (doc_type, doc_id);

CREATE OR REPLACE FUNCTION public.jos_balance(_item uuid, _location text)
RETURNS numeric LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public AS $$
  SELECT COALESCE(SUM(qty), 0) FROM jos_stock_movements WHERE item_id = _item AND location = _location;
$$;
REVOKE ALL ON FUNCTION public.jos_balance(uuid, text) FROM PUBLIC, anon, authenticated;

-- One ledger row; an outgoing row is refused if it would take the location
-- below zero. The per-item lock serialises concurrent postings of one item.
CREATE OR REPLACE FUNCTION public.jos_move(_factory uuid, _ref text, _date date, _item uuid, _location text,
  _qty numeric, _cost numeric, _type text, _doc_type text, _doc uuid, _party text, _note text)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE v_bal numeric; v_name text;
BEGIN
  IF NOT EXISTS (SELECT 1 FROM jos_items WHERE id = _item AND factory_id = _factory) THEN
    RAISE EXCEPTION 'Item does not belong to this factory';
  END IF;
  PERFORM pg_advisory_xact_lock(hashtext('jos_stock:' || _item::text || ':' || _location));
  IF _qty < 0 THEN
    v_bal := public.jos_balance(_item, _location);
    IF v_bal + _qty < 0 THEN
      v_name := (SELECT name FROM jos_items WHERE id = _item);
      RAISE EXCEPTION 'Not enough % in %: available %, needed %', v_name, _location, v_bal, -_qty;
    END IF;
  END IF;
  INSERT INTO jos_stock_movements (factory_id, ref, movement_date, item_id, location, qty, unit_cost,
    movement_type, doc_type, doc_id, party, note, created_by)
  VALUES (_factory, _ref, COALESCE(_date, current_date), _item, _location, _qty, COALESCE(_cost, 0),
    _type, _doc_type, _doc, _party, _note, auth.uid());
END;
$$;
REVOKE ALL ON FUNCTION public.jos_move(uuid, text, date, uuid, text, numeric, numeric, text, text, uuid, text, text) FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION public.jos_item_kind(_factory uuid, _item uuid)
RETURNS text LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public AS $$
DECLARE v text;
BEGIN
  v := (SELECT kind FROM jos_items WHERE id = _item AND factory_id = _factory AND active);
  IF v IS NULL THEN RAISE EXCEPTION 'Unknown or inactive Jos item'; END IF;
  RETURN v;
END;
$$;
REVOKE ALL ON FUNCTION public.jos_item_kind(uuid, uuid) FROM PUBLIC, anon, authenticated;

-- Create or edit an item (Store). Price changes are audit-logged.
CREATE OR REPLACE FUNCTION public.jos_save_item(_factory uuid, _id uuid, _kind text, _name text, _unit text,
  _unit_cost numeric, _selling_price numeric, _reorder_level numeric, _active boolean DEFAULT true)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE v_id uuid; v_old jsonb;
BEGIN
  PERFORM public.jos_require(_factory, 'store', true);
  IF _kind NOT IN ('raw','packaging','finished') THEN RAISE EXCEPTION 'Invalid item type'; END IF;
  IF _id IS NULL THEN
    INSERT INTO jos_items (factory_id, kind, name, unit, unit_cost, selling_price, reorder_level, active, created_by)
    VALUES (_factory, _kind, trim(_name), COALESCE(NULLIF(trim(_unit), ''), 'Piece'), COALESCE(_unit_cost, 0),
            COALESCE(_selling_price, 0), COALESCE(_reorder_level, 0), COALESCE(_active, true), auth.uid())
    RETURNING id INTO v_id;
    PERFORM public.jos_audit(_factory, 'store', 'jos_item_create', 'jos_items', v_id, NULL,
      jsonb_build_object('kind', _kind, 'name', _name, 'unit_cost', _unit_cost, 'selling_price', _selling_price));
  ELSE
    v_old := (SELECT to_jsonb(i) FROM jos_items i WHERE id = _id AND factory_id = _factory);
    IF v_old IS NULL THEN RAISE EXCEPTION 'Item not found'; END IF;
    UPDATE jos_items SET name = trim(_name), unit = COALESCE(NULLIF(trim(_unit), ''), unit),
           unit_cost = COALESCE(_unit_cost, unit_cost), selling_price = COALESCE(_selling_price, selling_price),
           reorder_level = COALESCE(_reorder_level, reorder_level), active = COALESCE(_active, active),
           updated_at = now()
     WHERE id = _id AND factory_id = _factory;
    v_id := _id;
    PERFORM public.jos_audit(_factory, 'store', 'jos_item_update', 'jos_items', v_id, NULL,
      (SELECT to_jsonb(i) FROM jos_items i WHERE id = _id), v_old);
  END IF;
  RETURN v_id;
END;
$$;

-- Store and production balances, with value, per item.
CREATE OR REPLACE FUNCTION public.jos_stock_balances(_factory uuid)
RETURNS TABLE (item_id uuid, kind text, name text, unit text, unit_cost numeric, selling_price numeric,
               reorder_level numeric, active boolean, store_qty numeric, production_qty numeric)
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public AS $$
#variable_conflict use_column
BEGIN
  IF NOT public.jos_can(auth.uid(), _factory, NULL, false) THEN
    RAISE EXCEPTION 'No access to this factory' USING ERRCODE = '42501';
  END IF;
  RETURN QUERY
  SELECT i.id, i.kind, i.name, i.unit, i.unit_cost, i.selling_price, i.reorder_level, i.active,
         COALESCE(SUM(m.qty) FILTER (WHERE m.location = 'store'), 0),
         COALESCE(SUM(m.qty) FILTER (WHERE m.location = 'production'), 0)
    FROM jos_items i LEFT JOIN jos_stock_movements m ON m.item_id = i.id
   WHERE i.factory_id = _factory
   GROUP BY i.id ORDER BY i.kind, i.name;
END;
$$;
GRANT EXECUTE ON FUNCTION public.jos_stock_balances(uuid) TO authenticated;

-- Opening / in / out / closing per item and location over a period.
CREATE OR REPLACE FUNCTION public.jos_stock_period(_factory uuid, _from date, _to date, _location text DEFAULT 'store')
RETURNS TABLE (item_id uuid, kind text, name text, unit text, opening numeric, qty_in numeric, qty_out numeric, closing numeric)
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public AS $$
#variable_conflict use_column
BEGIN
  IF NOT public.jos_can(auth.uid(), _factory, NULL, false) THEN
    RAISE EXCEPTION 'No access to this factory' USING ERRCODE = '42501';
  END IF;
  RETURN QUERY
  SELECT i.id, i.kind, i.name, i.unit,
         COALESCE(SUM(m.qty) FILTER (WHERE m.movement_date < _from), 0),
         COALESCE(SUM(m.qty) FILTER (WHERE m.movement_date BETWEEN _from AND _to AND m.qty > 0), 0),
         COALESCE(-SUM(m.qty) FILTER (WHERE m.movement_date BETWEEN _from AND _to AND m.qty < 0), 0),
         COALESCE(SUM(m.qty) FILTER (WHERE m.movement_date <= _to), 0)
    FROM jos_items i
    LEFT JOIN jos_stock_movements m ON m.item_id = i.id AND m.location = _location
   WHERE i.factory_id = _factory
   GROUP BY i.id ORDER BY i.kind, i.name;
END;
$$;
GRANT EXECUTE ON FUNCTION public.jos_stock_period(uuid, date, date, text) TO authenticated;

-- 5. Store: receiving ---------------------------------------------------------
CREATE TABLE IF NOT EXISTS public.jos_receipts (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  factory_id uuid NOT NULL REFERENCES public.factories(id),
  ref text NOT NULL UNIQUE,
  receipt_date date NOT NULL,
  supplier text NOT NULL,
  invoice_no text,
  note text,
  total_value numeric(14,2) NOT NULL DEFAULT 0,
  created_by uuid REFERENCES auth.users(id),
  created_at timestamptz NOT NULL DEFAULT now()
);
CREATE TABLE IF NOT EXISTS public.jos_receipt_lines (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  receipt_id uuid NOT NULL REFERENCES public.jos_receipts(id),
  item_id uuid NOT NULL REFERENCES public.jos_items(id),
  qty numeric(14,3) NOT NULL CHECK (qty > 0),
  unit_cost numeric(14,2) NOT NULL DEFAULT 0 CHECK (unit_cost >= 0)
);
CREATE INDEX IF NOT EXISTS jos_receipts_f_idx ON public.jos_receipts (factory_id, receipt_date);
CREATE INDEX IF NOT EXISTS jos_receipt_lines_r_idx ON public.jos_receipt_lines (receipt_id);

-- _lines: [{"item_id": "...", "qty": 10, "unit_cost": 500}]
CREATE OR REPLACE FUNCTION public.jos_receive_stock(_factory uuid, _date date, _supplier text, _invoice_no text,
  _note text, _lines jsonb)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE v_id uuid; v_ref text; l jsonb; v_total numeric := 0; v_qty numeric; v_cost numeric; v_item uuid;
BEGIN
  PERFORM public.jos_require(_factory, 'store', true);
  IF trim(COALESCE(_supplier, '')) = '' THEN RAISE EXCEPTION 'Supplier is required'; END IF;
  IF jsonb_array_length(COALESCE(_lines, '[]')) = 0 THEN RAISE EXCEPTION 'Add at least one item'; END IF;
  IF _date > current_date THEN RAISE EXCEPTION 'Receipt date cannot be in the future'; END IF;
  v_ref := public.jos_next_ref(_factory, 'RCV');
  INSERT INTO jos_receipts (factory_id, ref, receipt_date, supplier, invoice_no, note, created_by)
  VALUES (_factory, v_ref, COALESCE(_date, current_date), trim(_supplier), _invoice_no, _note, auth.uid())
  RETURNING id INTO v_id;
  FOR l IN SELECT * FROM jsonb_array_elements(_lines) LOOP
    v_item := (l->>'item_id')::uuid; v_qty := (l->>'qty')::numeric; v_cost := COALESCE((l->>'unit_cost')::numeric, 0);
    IF v_qty IS NULL OR v_qty <= 0 THEN RAISE EXCEPTION 'Quantities must be above zero'; END IF;
    IF public.jos_item_kind(_factory, v_item) NOT IN ('raw','packaging') THEN
      RAISE EXCEPTION 'Only raw and packaging materials are received from suppliers; finished goods come from Production';
    END IF;
    INSERT INTO jos_receipt_lines (receipt_id, item_id, qty, unit_cost) VALUES (v_id, v_item, v_qty, v_cost);
    PERFORM public.jos_move(_factory, v_ref, _date, v_item, 'store', v_qty, v_cost, 'receipt', 'receipt', v_id, _supplier, _note);
    IF v_cost > 0 THEN UPDATE jos_items SET unit_cost = v_cost, updated_at = now() WHERE id = v_item; END IF;
    v_total := v_total + v_qty * v_cost;
  END LOOP;
  UPDATE jos_receipts SET total_value = v_total WHERE id = v_id;
  PERFORM public.jos_audit(_factory, 'store', 'jos_receive', 'jos_receipts', v_id, v_ref,
    jsonb_build_object('supplier', _supplier, 'lines', _lines, 'total', v_total));
  RETURN v_id;
END;
$$;

-- 6. Production material requests and Store issues ---------------------------
CREATE TABLE IF NOT EXISTS public.jos_material_requests (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  factory_id uuid NOT NULL REFERENCES public.factories(id),
  ref text NOT NULL UNIQUE,
  request_date date NOT NULL,
  shift text NOT NULL CHECK (shift IN ('morning','afternoon')),
  purpose text,
  status text NOT NULL DEFAULT 'pending' CHECK (status IN ('pending','approved','rejected','issued')),
  requested_by uuid REFERENCES auth.users(id),
  decided_by uuid REFERENCES auth.users(id),
  decided_at timestamptz,
  decision_note text,
  issued_by uuid REFERENCES auth.users(id),
  issued_at timestamptz,
  issue_ref text,
  created_at timestamptz NOT NULL DEFAULT now()
);
CREATE TABLE IF NOT EXISTS public.jos_material_request_lines (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  request_id uuid NOT NULL REFERENCES public.jos_material_requests(id),
  item_id uuid NOT NULL REFERENCES public.jos_items(id),
  qty_requested numeric(14,3) NOT NULL CHECK (qty_requested > 0),
  qty_approved numeric(14,3) CHECK (qty_approved >= 0),
  qty_issued numeric(14,3) CHECK (qty_issued >= 0)
);
CREATE INDEX IF NOT EXISTS jos_mr_f_idx ON public.jos_material_requests (factory_id, status, request_date);
CREATE INDEX IF NOT EXISTS jos_mrl_r_idx ON public.jos_material_request_lines (request_id);

CREATE OR REPLACE FUNCTION public.jos_request_materials(_factory uuid, _date date, _shift text, _purpose text, _lines jsonb)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE v_id uuid; v_ref text; l jsonb; v_item uuid; v_qty numeric;
BEGIN
  PERFORM public.jos_require(_factory, 'production', true);
  IF jsonb_array_length(COALESCE(_lines, '[]')) = 0 THEN RAISE EXCEPTION 'Add at least one material'; END IF;
  v_ref := public.jos_next_ref(_factory, 'MRQ');
  INSERT INTO jos_material_requests (factory_id, ref, request_date, shift, purpose, requested_by)
  VALUES (_factory, v_ref, COALESCE(_date, current_date), _shift, _purpose, auth.uid()) RETURNING id INTO v_id;
  FOR l IN SELECT * FROM jsonb_array_elements(_lines) LOOP
    v_item := (l->>'item_id')::uuid; v_qty := (l->>'qty')::numeric;
    IF v_qty IS NULL OR v_qty <= 0 THEN RAISE EXCEPTION 'Quantities must be above zero'; END IF;
    IF public.jos_item_kind(_factory, v_item) NOT IN ('raw','packaging') THEN
      RAISE EXCEPTION 'Only raw and packaging materials can be requested';
    END IF;
    INSERT INTO jos_material_request_lines (request_id, item_id, qty_requested) VALUES (v_id, v_item, v_qty);
  END LOOP;
  PERFORM public.jos_audit(_factory, 'production', 'jos_request_materials', 'jos_material_requests', v_id, v_ref,
    jsonb_build_object('shift', _shift, 'lines', _lines));
  RETURN v_id;
END;
$$;

-- Store approves (optionally lower quantities: [{"line_id","qty"}]) or rejects.
CREATE OR REPLACE FUNCTION public.jos_decide_request(_request uuid, _approve boolean, _note text, _lines jsonb DEFAULT NULL)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE r jos_material_requests%ROWTYPE; l jsonb;
BEGIN
  SELECT * INTO r FROM jos_material_requests WHERE id = _request FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Request not found'; END IF;
  PERFORM public.jos_require(r.factory_id, 'store', true);
  IF r.status <> 'pending' THEN RAISE EXCEPTION 'This request is already %', r.status; END IF;
  IF NOT _approve AND trim(COALESCE(_note, '')) = '' THEN RAISE EXCEPTION 'Give a reason for rejecting'; END IF;
  UPDATE jos_material_request_lines SET qty_approved = CASE WHEN _approve THEN qty_requested ELSE 0 END
   WHERE request_id = _request;
  IF _approve AND _lines IS NOT NULL THEN
    FOR l IN SELECT * FROM jsonb_array_elements(_lines) LOOP
      UPDATE jos_material_request_lines
         SET qty_approved = LEAST(qty_requested, GREATEST(0, (l->>'qty')::numeric))
       WHERE id = (l->>'line_id')::uuid AND request_id = _request;
    END LOOP;
  END IF;
  UPDATE jos_material_requests
     SET status = CASE WHEN _approve THEN 'approved' ELSE 'rejected' END,
         decided_by = auth.uid(), decided_at = now(), decision_note = _note
   WHERE id = _request;
  PERFORM public.jos_audit(r.factory_id, 'store', CASE WHEN _approve THEN 'jos_approve_request' ELSE 'jos_reject_request' END,
    'jos_material_requests', _request, r.ref, jsonb_build_object('note', _note, 'lines', _lines),
    jsonb_build_object('status', r.status));
END;
$$;

-- Store issues an approved request: Store stock out, Production hall in.
CREATE OR REPLACE FUNCTION public.jos_issue_request(_request uuid, _date date DEFAULT NULL)
RETURNS text LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE r jos_material_requests%ROWTYPE; l record; v_ref text; v_cost numeric;
BEGIN
  SELECT * INTO r FROM jos_material_requests WHERE id = _request FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Request not found'; END IF;
  PERFORM public.jos_require(r.factory_id, 'store', true);
  IF r.status <> 'approved' THEN RAISE EXCEPTION 'Only approved requests can be issued (this one is %)', r.status; END IF;
  v_ref := public.jos_next_ref(r.factory_id, 'ISS');
  FOR l IN SELECT * FROM jos_material_request_lines WHERE request_id = _request AND qty_approved > 0 LOOP
    v_cost := (SELECT unit_cost FROM jos_items WHERE id = l.item_id);
    PERFORM public.jos_move(r.factory_id, v_ref, COALESCE(_date, current_date), l.item_id, 'store', -l.qty_approved, v_cost,
      'issue', 'material_request', _request, 'Production', r.ref);
    PERFORM public.jos_move(r.factory_id, v_ref, COALESCE(_date, current_date), l.item_id, 'production', l.qty_approved, v_cost,
      'issue', 'material_request', _request, 'Store', r.ref);
    UPDATE jos_material_request_lines SET qty_issued = l.qty_approved WHERE id = l.id;
  END LOOP;
  UPDATE jos_material_requests SET status = 'issued', issued_by = auth.uid(), issued_at = now(), issue_ref = v_ref
   WHERE id = _request;
  PERFORM public.jos_audit(r.factory_id, 'store', 'jos_issue_materials', 'jos_material_requests', _request, v_ref,
    jsonb_build_object('request', r.ref));
  RETURN v_ref;
END;
$$;

-- 7. Material returns (Production -> Store) and stock adjustments / transfers
CREATE TABLE IF NOT EXISTS public.jos_material_returns (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  factory_id uuid NOT NULL REFERENCES public.factories(id),
  ref text NOT NULL UNIQUE,
  return_date date NOT NULL,
  item_id uuid NOT NULL REFERENCES public.jos_items(id),
  qty numeric(14,3) NOT NULL CHECK (qty > 0),
  reason text,
  created_by uuid REFERENCES auth.users(id),
  created_at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS jos_mret_f_idx ON public.jos_material_returns (factory_id, return_date);

CREATE OR REPLACE FUNCTION public.jos_return_materials(_factory uuid, _date date, _item uuid, _qty numeric, _reason text)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE v_id uuid := gen_random_uuid(); v_ref text; v_cost numeric;
BEGIN
  IF NOT (public.jos_can(auth.uid(), _factory, 'production', true) OR public.jos_can(auth.uid(), _factory, 'store', true)) THEN
    RAISE EXCEPTION 'You do not have posting access to Jos production or store' USING ERRCODE = '42501';
  END IF;
  IF COALESCE(_qty, 0) <= 0 THEN RAISE EXCEPTION 'Quantity must be above zero'; END IF;
  IF public.jos_item_kind(_factory, _item) NOT IN ('raw','packaging') THEN
    RAISE EXCEPTION 'Only unused raw or packaging materials are returned to the Store';
  END IF;
  v_ref := public.jos_next_ref(_factory, 'MRT');
  v_cost := (SELECT unit_cost FROM jos_items WHERE id = _item);
  INSERT INTO jos_material_returns (id, factory_id, ref, return_date, item_id, qty, reason, created_by)
  VALUES (v_id, _factory, v_ref, COALESCE(_date, current_date), _item, _qty, _reason, auth.uid());
  PERFORM public.jos_move(_factory, v_ref, _date, _item, 'production', -_qty, v_cost, 'material_return', 'material_return', v_id, 'Store', _reason);
  PERFORM public.jos_move(_factory, v_ref, _date, _item, 'store', _qty, v_cost, 'material_return', 'material_return', v_id, 'Production', _reason);
  PERFORM public.jos_audit(_factory, 'production', 'jos_return_materials', 'jos_material_returns', v_id, v_ref,
    jsonb_build_object('item_id', _item, 'qty', _qty, 'reason', _reason));
  RETURN v_id;
END;
$$;

CREATE TABLE IF NOT EXISTS public.jos_stock_adjustments (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  factory_id uuid NOT NULL REFERENCES public.factories(id),
  ref text NOT NULL UNIQUE,
  adjustment_date date NOT NULL,
  item_id uuid NOT NULL REFERENCES public.jos_items(id),
  location text NOT NULL CHECK (location IN ('store','production')),
  qty_change numeric(14,3) NOT NULL CHECK (qty_change <> 0),
  reason text NOT NULL CHECK (length(trim(reason)) > 0),
  is_opening boolean NOT NULL DEFAULT false,
  status text NOT NULL DEFAULT 'pending' CHECK (status IN ('pending','approved','rejected')),
  requested_by uuid REFERENCES auth.users(id),
  decided_by uuid REFERENCES auth.users(id),
  decided_at timestamptz,
  decision_note text,
  created_at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS jos_adj_f_idx ON public.jos_stock_adjustments (factory_id, status);

-- Store asks; only the Chairman/Admin approve (no unauthorized adjustments).
-- Opening balances are entered as an adjustment with is_opening = true.
CREATE OR REPLACE FUNCTION public.jos_request_adjustment(_factory uuid, _date date, _item uuid, _location text,
  _qty_change numeric, _reason text, _is_opening boolean DEFAULT false)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE v_id uuid := gen_random_uuid(); v_ref text;
BEGIN
  PERFORM public.jos_require(_factory, 'store', true);
  PERFORM public.jos_item_kind(_factory, _item);
  IF COALESCE(_qty_change, 0) = 0 THEN RAISE EXCEPTION 'Enter a quantity to add or remove'; END IF;
  IF trim(COALESCE(_reason, '')) = '' THEN RAISE EXCEPTION 'A reason is required'; END IF;
  v_ref := public.jos_next_ref(_factory, 'ADJ');
  INSERT INTO jos_stock_adjustments (id, factory_id, ref, adjustment_date, item_id, location, qty_change, reason, is_opening, requested_by)
  VALUES (v_id, _factory, v_ref, COALESCE(_date, current_date), _item, COALESCE(_location, 'store'), _qty_change, trim(_reason),
          COALESCE(_is_opening, false), auth.uid());
  PERFORM public.jos_audit(_factory, 'store', 'jos_request_adjustment', 'jos_stock_adjustments', v_id, v_ref,
    jsonb_build_object('item_id', _item, 'location', _location, 'qty_change', _qty_change, 'reason', _reason,
                       'opening', _is_opening, 'balance_before', public.jos_balance(_item, COALESCE(_location, 'store'))));
  RETURN v_id;
END;
$$;

CREATE OR REPLACE FUNCTION public.jos_decide_adjustment(_id uuid, _approve boolean, _note text)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE a jos_stock_adjustments%ROWTYPE; v_before numeric;
BEGIN
  SELECT * INTO a FROM jos_stock_adjustments WHERE id = _id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Adjustment not found'; END IF;
  IF NOT public.is_factory_switcher(auth.uid()) OR a.factory_id <> public.jos_factory_id() THEN
    RAISE EXCEPTION 'Only the Chairman or Admin can approve stock adjustments' USING ERRCODE = '42501';
  END IF;
  IF a.status <> 'pending' THEN RAISE EXCEPTION 'This adjustment is already %', a.status; END IF;
  v_before := public.jos_balance(a.item_id, a.location);
  IF _approve THEN
    PERFORM public.jos_move(a.factory_id, a.ref, a.adjustment_date, a.item_id, a.location, a.qty_change,
      (SELECT unit_cost FROM jos_items WHERE id = a.item_id), 'adjustment', 'adjustment', a.id, NULL, a.reason);
  END IF;
  UPDATE jos_stock_adjustments SET status = CASE WHEN _approve THEN 'approved' ELSE 'rejected' END,
         decided_by = auth.uid(), decided_at = now(), decision_note = _note WHERE id = _id;
  PERFORM public.jos_audit(a.factory_id, 'store', CASE WHEN _approve THEN 'jos_approve_adjustment' ELSE 'jos_reject_adjustment' END,
    'jos_stock_adjustments', _id, a.ref,
    jsonb_build_object('balance_after', public.jos_balance(a.item_id, a.location), 'note', _note),
    jsonb_build_object('balance_before', v_before, 'status', a.status));
END;
$$;

-- Goods sent out of the Jos Store to another site (record only: it never
-- credits another factory's stock -- factories stay isolated).
CREATE TABLE IF NOT EXISTS public.jos_stock_transfers (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  factory_id uuid NOT NULL REFERENCES public.factories(id),
  ref text NOT NULL UNIQUE,
  transfer_date date NOT NULL,
  item_id uuid NOT NULL REFERENCES public.jos_items(id),
  qty numeric(14,3) NOT NULL CHECK (qty > 0),
  destination text NOT NULL,
  collected_by text,
  note text,
  created_by uuid REFERENCES auth.users(id),
  created_at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS jos_trf_f_idx ON public.jos_stock_transfers (factory_id, transfer_date);

CREATE OR REPLACE FUNCTION public.jos_transfer_out(_factory uuid, _date date, _item uuid, _qty numeric,
  _destination text, _collected_by text, _note text)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE v_id uuid := gen_random_uuid(); v_ref text;
BEGIN
  PERFORM public.jos_require(_factory, 'store', true);
  PERFORM public.jos_item_kind(_factory, _item);
  IF COALESCE(_qty, 0) <= 0 THEN RAISE EXCEPTION 'Quantity must be above zero'; END IF;
  IF trim(COALESCE(_destination, '')) = '' THEN RAISE EXCEPTION 'Destination is required'; END IF;
  v_ref := public.jos_next_ref(_factory, 'TRF');
  INSERT INTO jos_stock_transfers (id, factory_id, ref, transfer_date, item_id, qty, destination, collected_by, note, created_by)
  VALUES (v_id, _factory, v_ref, COALESCE(_date, current_date), _item, _qty, trim(_destination), _collected_by, _note, auth.uid());
  PERFORM public.jos_move(_factory, v_ref, _date, _item, 'store', -_qty, (SELECT unit_cost FROM jos_items WHERE id = _item),
    'transfer_out', 'transfer', v_id, _destination, _note);
  PERFORM public.jos_audit(_factory, 'store', 'jos_transfer_out', 'jos_stock_transfers', v_id, v_ref,
    jsonb_build_object('item_id', _item, 'qty', _qty, 'destination', _destination));
  RETURN v_id;
END;
$$;

-- 8. Production -------------------------------------------------------------
CREATE TABLE IF NOT EXISTS public.jos_production_plans (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  factory_id uuid NOT NULL REFERENCES public.factories(id),
  ref text NOT NULL UNIQUE,
  plan_date date NOT NULL,
  shift text NOT NULL CHECK (shift IN ('morning','afternoon')),
  item_id uuid NOT NULL REFERENCES public.jos_items(id),
  target_qty numeric(14,3) NOT NULL CHECK (target_qty > 0),
  note text,
  status text NOT NULL DEFAULT 'planned' CHECK (status IN ('planned','cancelled')),
  created_by uuid REFERENCES auth.users(id),
  created_at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS jos_plan_f_idx ON public.jos_production_plans (factory_id, plan_date);

CREATE OR REPLACE FUNCTION public.jos_save_plan(_factory uuid, _date date, _shift text, _item uuid, _target numeric, _note text)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE v_id uuid := gen_random_uuid(); v_ref text;
BEGIN
  PERFORM public.jos_require(_factory, 'production', true);
  IF public.jos_item_kind(_factory, _item) <> 'finished' THEN RAISE EXCEPTION 'Plan a finished product'; END IF;
  IF COALESCE(_target, 0) <= 0 THEN RAISE EXCEPTION 'Target must be above zero'; END IF;
  v_ref := public.jos_next_ref(_factory, 'PLN');
  INSERT INTO jos_production_plans (id, factory_id, ref, plan_date, shift, item_id, target_qty, note, created_by)
  VALUES (v_id, _factory, v_ref, _date, _shift, _item, _target, _note, auth.uid());
  PERFORM public.jos_audit(_factory, 'production', 'jos_plan', 'jos_production_plans', v_id, v_ref,
    jsonb_build_object('date', _date, 'shift', _shift, 'item_id', _item, 'target', _target));
  RETURN v_id;
END;
$$;

CREATE OR REPLACE FUNCTION public.jos_cancel_plan(_id uuid, _reason text)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE p jos_production_plans%ROWTYPE;
BEGIN
  SELECT * INTO p FROM jos_production_plans WHERE id = _id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Plan not found'; END IF;
  PERFORM public.jos_require(p.factory_id, 'production', true);
  UPDATE jos_production_plans SET status = 'cancelled', note = concat_ws(' | ', note, 'Cancelled: ' || _reason) WHERE id = _id;
  PERFORM public.jos_audit(p.factory_id, 'production', 'jos_cancel_plan', 'jos_production_plans', _id, p.ref,
    jsonb_build_object('reason', _reason), jsonb_build_object('status', p.status));
END;
$$;

CREATE TABLE IF NOT EXISTS public.jos_production_runs (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  factory_id uuid NOT NULL REFERENCES public.factories(id),
  ref text NOT NULL UNIQUE,
  production_date date NOT NULL,
  shift text NOT NULL CHECK (shift IN ('morning','afternoon')),
  item_id uuid NOT NULL REFERENCES public.jos_items(id),
  plan_id uuid REFERENCES public.jos_production_plans(id),
  good_qty numeric(14,3) NOT NULL DEFAULT 0 CHECK (good_qty >= 0),
  damaged_qty numeric(14,3) NOT NULL DEFAULT 0 CHECK (damaged_qty >= 0),
  loss_qty numeric(14,3) NOT NULL DEFAULT 0 CHECK (loss_qty >= 0),
  damage_reason text,
  note text,
  status text NOT NULL DEFAULT 'submitted' CHECK (status IN ('submitted','approved','rejected')),
  transferred_qty numeric(14,3) NOT NULL DEFAULT 0 CHECK (transferred_qty >= 0),
  created_by uuid REFERENCES auth.users(id),
  created_at timestamptz NOT NULL DEFAULT now(),
  verified_by uuid REFERENCES auth.users(id),
  verified_at timestamptz,
  verify_note text,
  CHECK (good_qty + damaged_qty + loss_qty > 0),
  CHECK (transferred_qty <= good_qty)
);
CREATE TABLE IF NOT EXISTS public.jos_production_consumption (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  run_id uuid NOT NULL REFERENCES public.jos_production_runs(id),
  item_id uuid NOT NULL REFERENCES public.jos_items(id),
  qty numeric(14,3) NOT NULL CHECK (qty > 0)
);
CREATE INDEX IF NOT EXISTS jos_run_f_idx ON public.jos_production_runs (factory_id, production_date, status);
CREATE INDEX IF NOT EXISTS jos_cons_r_idx ON public.jos_production_consumption (run_id);

-- Production submits a shift's output. Materials consumed leave the
-- production hall at once (so they can't be used twice); good output enters
-- the hall only when the Store / Admin verifies the record.
CREATE OR REPLACE FUNCTION public.jos_submit_production(_factory uuid, _date date, _shift text, _item uuid,
  _good numeric, _damaged numeric, _loss numeric, _damage_reason text, _note text, _consumption jsonb, _plan uuid DEFAULT NULL)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE v_id uuid := gen_random_uuid(); v_ref text; l jsonb; v_item uuid; v_qty numeric;
BEGIN
  PERFORM public.jos_require(_factory, 'production', true);
  IF public.jos_item_kind(_factory, _item) <> 'finished' THEN RAISE EXCEPTION 'Output must be a finished product'; END IF;
  IF _shift NOT IN ('morning','afternoon') THEN RAISE EXCEPTION 'Shift must be morning or afternoon'; END IF;
  IF _date > current_date THEN RAISE EXCEPTION 'Production date cannot be in the future'; END IF;
  IF COALESCE(_good,0) < 0 OR COALESCE(_damaged,0) < 0 OR COALESCE(_loss,0) < 0 THEN RAISE EXCEPTION 'Quantities cannot be negative'; END IF;
  IF COALESCE(_damaged,0) + COALESCE(_loss,0) > 0 AND trim(COALESCE(_damage_reason,'')) = '' THEN
    RAISE EXCEPTION 'Give a reason for damaged products / losses';
  END IF;
  IF jsonb_array_length(COALESCE(_consumption, '[]')) = 0 THEN RAISE EXCEPTION 'Record the materials consumed'; END IF;
  v_ref := public.jos_next_ref(_factory, 'PRD');
  INSERT INTO jos_production_runs (id, factory_id, ref, production_date, shift, item_id, plan_id, good_qty, damaged_qty, loss_qty,
    damage_reason, note, created_by)
  VALUES (v_id, _factory, v_ref, _date, _shift, _item, _plan, COALESCE(_good,0), COALESCE(_damaged,0), COALESCE(_loss,0),
    _damage_reason, _note, auth.uid());
  FOR l IN SELECT * FROM jsonb_array_elements(_consumption) LOOP
    v_item := (l->>'item_id')::uuid; v_qty := (l->>'qty')::numeric;
    IF v_qty IS NULL OR v_qty <= 0 THEN RAISE EXCEPTION 'Consumed quantities must be above zero'; END IF;
    IF public.jos_item_kind(_factory, v_item) NOT IN ('raw','packaging') THEN RAISE EXCEPTION 'Only materials are consumed'; END IF;
    INSERT INTO jos_production_consumption (run_id, item_id, qty) VALUES (v_id, v_item, v_qty);
    PERFORM public.jos_move(_factory, v_ref, _date, v_item, 'production', -v_qty, (SELECT unit_cost FROM jos_items WHERE id = v_item),
      'consumption', 'production_run', v_id, NULL, _note);
  END LOOP;
  PERFORM public.jos_audit(_factory, 'production', 'jos_submit_production', 'jos_production_runs', v_id, v_ref,
    jsonb_build_object('shift', _shift, 'item_id', _item, 'good', _good, 'damaged', _damaged, 'loss', _loss, 'consumption', _consumption));
  RETURN v_id;
END;
$$;

CREATE OR REPLACE FUNCTION public.jos_verify_production(_run uuid, _approve boolean, _note text)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE r jos_production_runs%ROWTYPE; c record;
BEGIN
  SELECT * INTO r FROM jos_production_runs WHERE id = _run FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Production record not found'; END IF;
  IF NOT (public.is_factory_switcher(auth.uid()) AND r.factory_id = public.jos_factory_id())
     AND NOT public.jos_can(auth.uid(), r.factory_id, 'store', true) THEN
    RAISE EXCEPTION 'Only the Store or the Chairman/Admin verify production' USING ERRCODE = '42501';
  END IF;
  IF r.status <> 'submitted' THEN RAISE EXCEPTION 'This record is already %', r.status; END IF;
  IF NOT _approve AND trim(COALESCE(_note, '')) = '' THEN RAISE EXCEPTION 'Give a reason for rejecting'; END IF;
  IF _approve THEN
    IF r.good_qty > 0 THEN
      PERFORM public.jos_move(r.factory_id, r.ref, r.production_date, r.item_id, 'production', r.good_qty,
        (SELECT unit_cost FROM jos_items WHERE id = r.item_id), 'production_output', 'production_run', r.id, NULL, 'Verified output');
    END IF;
  ELSE
    -- Rejected: the materials it consumed go back to the production hall.
    FOR c IN SELECT * FROM jos_production_consumption WHERE run_id = r.id LOOP
      PERFORM public.jos_move(r.factory_id, r.ref, r.production_date, c.item_id, 'production', c.qty,
        (SELECT unit_cost FROM jos_items WHERE id = c.item_id), 'consumption', 'production_run', r.id, NULL, 'Reversed: record rejected');
    END LOOP;
  END IF;
  UPDATE jos_production_runs SET status = CASE WHEN _approve THEN 'approved' ELSE 'rejected' END,
         verified_by = auth.uid(), verified_at = now(), verify_note = _note WHERE id = _run;
  PERFORM public.jos_audit(r.factory_id, 'production', CASE WHEN _approve THEN 'jos_approve_production' ELSE 'jos_reject_production' END,
    'jos_production_runs', _run, r.ref, jsonb_build_object('note', _note), jsonb_build_object('status', r.status));
END;
$$;

-- Approved finished goods: production hall -> Store.
CREATE OR REPLACE FUNCTION public.jos_transfer_finished(_run uuid, _qty numeric, _date date DEFAULT NULL)
RETURNS text LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE r jos_production_runs%ROWTYPE; v_ref text; v_cost numeric;
BEGIN
  SELECT * INTO r FROM jos_production_runs WHERE id = _run FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Production record not found'; END IF;
  PERFORM public.jos_require(r.factory_id, 'production', true);
  IF r.status <> 'approved' THEN RAISE EXCEPTION 'Only verified production can be transferred to the Store'; END IF;
  IF COALESCE(_qty, 0) <= 0 THEN RAISE EXCEPTION 'Quantity must be above zero'; END IF;
  IF r.transferred_qty + _qty > r.good_qty THEN
    RAISE EXCEPTION 'Only % left to transfer from %', r.good_qty - r.transferred_qty, r.ref;
  END IF;
  v_ref := public.jos_next_ref(r.factory_id, 'FGT');
  v_cost := (SELECT unit_cost FROM jos_items WHERE id = r.item_id);
  PERFORM public.jos_move(r.factory_id, v_ref, COALESCE(_date, current_date), r.item_id, 'production', -_qty, v_cost,
    'finished_transfer', 'production_run', r.id, 'Store', r.ref);
  PERFORM public.jos_move(r.factory_id, v_ref, COALESCE(_date, current_date), r.item_id, 'store', _qty, v_cost,
    'finished_transfer', 'production_run', r.id, 'Production', r.ref);
  UPDATE jos_production_runs SET transferred_qty = transferred_qty + _qty WHERE id = _run;
  PERFORM public.jos_audit(r.factory_id, 'production', 'jos_transfer_finished', 'jos_production_runs', _run, v_ref,
    jsonb_build_object('qty', _qty, 'run', r.ref), jsonb_build_object('transferred_qty', r.transferred_qty));
  RETURN v_ref;
END;
$$;

-- 9. Sales --------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS public.jos_customers (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  factory_id uuid NOT NULL REFERENCES public.factories(id),
  code text NOT NULL UNIQUE,
  name text NOT NULL CHECK (length(trim(name)) > 0),
  kind text NOT NULL DEFAULT 'customer' CHECK (kind IN ('customer','distributor')),
  phone text,
  address text,
  opening_balance numeric(14,2) NOT NULL DEFAULT 0,
  credit_limit numeric(14,2) NOT NULL DEFAULT 0 CHECK (credit_limit >= 0),
  active boolean NOT NULL DEFAULT true,
  created_by uuid REFERENCES auth.users(id),
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS jos_cust_f_idx ON public.jos_customers (factory_id, name);

CREATE OR REPLACE FUNCTION public.jos_save_customer(_factory uuid, _id uuid, _name text, _kind text, _phone text,
  _address text, _opening_balance numeric, _credit_limit numeric, _active boolean DEFAULT true)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE v_id uuid; v_old jsonb;
BEGIN
  PERFORM public.jos_require(_factory, 'sales', true);
  IF trim(COALESCE(_name, '')) = '' THEN RAISE EXCEPTION 'Customer name is required'; END IF;
  IF _id IS NULL THEN
    INSERT INTO jos_customers (factory_id, code, name, kind, phone, address, opening_balance, credit_limit, active, created_by)
    VALUES (_factory, public.jos_next_ref(_factory, 'CUS'), trim(_name), COALESCE(_kind, 'customer'), _phone, _address,
            COALESCE(_opening_balance, 0), COALESCE(_credit_limit, 0), COALESCE(_active, true), auth.uid())
    RETURNING id INTO v_id;
    PERFORM public.jos_audit(_factory, 'sales', 'jos_customer_create', 'jos_customers', v_id, NULL,
      jsonb_build_object('name', _name, 'kind', _kind, 'opening_balance', _opening_balance));
  ELSE
    v_old := (SELECT to_jsonb(c) FROM jos_customers c WHERE id = _id AND factory_id = _factory);
    IF v_old IS NULL THEN RAISE EXCEPTION 'Customer not found'; END IF;
    -- The opening balance is fixed once sales or payments exist.
    IF COALESCE(_opening_balance, (v_old->>'opening_balance')::numeric) <> (v_old->>'opening_balance')::numeric
       AND (EXISTS (SELECT 1 FROM jos_sales WHERE customer_id = _id) OR EXISTS (SELECT 1 FROM jos_payments WHERE customer_id = _id)) THEN
      RAISE EXCEPTION 'The opening balance cannot change after sales or payments have been recorded';
    END IF;
    UPDATE jos_customers SET name = trim(_name), kind = COALESCE(_kind, kind), phone = _phone, address = _address,
           opening_balance = COALESCE(_opening_balance, opening_balance), credit_limit = COALESCE(_credit_limit, credit_limit),
           active = COALESCE(_active, active), updated_at = now()
     WHERE id = _id;
    v_id := _id;
    PERFORM public.jos_audit(_factory, 'sales', 'jos_customer_update', 'jos_customers', v_id, NULL,
      (SELECT to_jsonb(c) FROM jos_customers c WHERE id = _id), v_old);
  END IF;
  RETURN v_id;
END;
$$;

CREATE TABLE IF NOT EXISTS public.jos_sales (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  factory_id uuid NOT NULL REFERENCES public.factories(id),
  ref text NOT NULL UNIQUE,
  client_ref text NOT NULL,
  sale_date date NOT NULL,
  customer_id uuid REFERENCES public.jos_customers(id),
  customer_name text NOT NULL,
  subtotal numeric(14,2) NOT NULL DEFAULT 0,
  discount numeric(14,2) NOT NULL DEFAULT 0 CHECK (discount >= 0),
  total numeric(14,2) NOT NULL DEFAULT 0 CHECK (total >= 0),
  note text,
  status text NOT NULL DEFAULT 'posted' CHECK (status IN ('posted','voided')),
  dispatch_status text NOT NULL DEFAULT 'pending' CHECK (dispatch_status IN ('pending','dispatched')),
  created_by uuid REFERENCES auth.users(id),
  created_at timestamptz NOT NULL DEFAULT now(),
  voided_by uuid REFERENCES auth.users(id),
  voided_at timestamptz,
  void_reason text,
  UNIQUE (factory_id, client_ref)
);
CREATE TABLE IF NOT EXISTS public.jos_sale_lines (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  sale_id uuid NOT NULL REFERENCES public.jos_sales(id),
  item_id uuid NOT NULL REFERENCES public.jos_items(id),
  qty numeric(14,3) NOT NULL CHECK (qty > 0),
  unit_price numeric(14,2) NOT NULL CHECK (unit_price >= 0),
  line_total numeric(14,2) NOT NULL
);
CREATE INDEX IF NOT EXISTS jos_sales_f_idx ON public.jos_sales (factory_id, sale_date, status);
CREATE INDEX IF NOT EXISTS jos_sales_c_idx ON public.jos_sales (customer_id);
CREATE INDEX IF NOT EXISTS jos_sale_lines_s_idx ON public.jos_sale_lines (sale_id);

CREATE TABLE IF NOT EXISTS public.jos_payments (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  factory_id uuid NOT NULL REFERENCES public.factories(id),
  ref text NOT NULL UNIQUE,
  payment_date date NOT NULL,
  customer_id uuid REFERENCES public.jos_customers(id),
  sale_id uuid REFERENCES public.jos_sales(id),
  payer_name text NOT NULL,
  amount numeric(14,2) NOT NULL CHECK (amount > 0),
  method text NOT NULL CHECK (method IN ('cash','transfer','pos','cheque')),
  account text NOT NULL CHECK (account IN ('cash','bank')),
  reference_no text,
  note text,
  status text NOT NULL DEFAULT 'recorded' CHECK (status IN ('recorded','verified','reversed')),
  received_by uuid REFERENCES auth.users(id),
  created_at timestamptz NOT NULL DEFAULT now(),
  verified_by uuid REFERENCES auth.users(id),
  verified_at timestamptz,
  reversed_by uuid REFERENCES auth.users(id),
  reversed_at timestamptz,
  reversal_reason text
);
CREATE INDEX IF NOT EXISTS jos_pay_f_idx ON public.jos_payments (factory_id, payment_date, status);
CREATE INDEX IF NOT EXISTS jos_pay_c_idx ON public.jos_payments (customer_id);
CREATE INDEX IF NOT EXISTS jos_pay_s_idx ON public.jos_payments (sale_id);

CREATE TABLE IF NOT EXISTS public.jos_cash_book (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  factory_id uuid NOT NULL REFERENCES public.factories(id),
  ref text NOT NULL,
  entry_date date NOT NULL,
  account text NOT NULL CHECK (account IN ('cash','bank')),
  amount numeric(14,2) NOT NULL CHECK (amount <> 0),
  source text NOT NULL CHECK (source IN ('payment','payment_reversal','expense','expense_reversal','refund','deposit','withdrawal','other_in','other_out')),
  source_id uuid,
  description text,
  created_by uuid REFERENCES auth.users(id),
  created_at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS jos_cash_f_idx ON public.jos_cash_book (factory_id, entry_date, account);

CREATE OR REPLACE FUNCTION public.jos_cash(_factory uuid, _ref text, _date date, _account text, _amount numeric,
  _source text, _source_id uuid, _desc text)
RETURNS void LANGUAGE sql SECURITY DEFINER SET search_path = public AS $$
  INSERT INTO jos_cash_book (factory_id, ref, entry_date, account, amount, source, source_id, description, created_by)
  VALUES (_factory, _ref, COALESCE(_date, current_date), _account, _amount, _source, _source_id, _desc, auth.uid());
$$;
REVOKE ALL ON FUNCTION public.jos_cash(uuid, text, date, text, numeric, text, uuid, text) FROM PUBLIC, anon, authenticated;

CREATE TABLE IF NOT EXISTS public.jos_sales_returns (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  factory_id uuid NOT NULL REFERENCES public.factories(id),
  ref text NOT NULL UNIQUE,
  sale_id uuid NOT NULL REFERENCES public.jos_sales(id),
  return_date date NOT NULL,
  reason text NOT NULL,
  total_credit numeric(14,2) NOT NULL DEFAULT 0,
  -- NULL = credited to the customer's account; 'cash'/'bank' = refunded.
  refund_account text CHECK (refund_account IN ('cash','bank')),
  created_by uuid REFERENCES auth.users(id),
  created_at timestamptz NOT NULL DEFAULT now()
);
CREATE TABLE IF NOT EXISTS public.jos_sales_return_lines (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  return_id uuid NOT NULL REFERENCES public.jos_sales_returns(id),
  sale_line_id uuid NOT NULL REFERENCES public.jos_sale_lines(id),
  item_id uuid NOT NULL REFERENCES public.jos_items(id),
  qty numeric(14,3) NOT NULL CHECK (qty > 0),
  unit_price numeric(14,2) NOT NULL
);
CREATE INDEX IF NOT EXISTS jos_sret_f_idx ON public.jos_sales_returns (factory_id, return_date);
CREATE INDEX IF NOT EXISTS jos_sret_s_idx ON public.jos_sales_returns (sale_id);
CREATE INDEX IF NOT EXISTS jos_sretl_idx ON public.jos_sales_return_lines (sale_line_id);

-- Outstanding on one sale: total - active payments - returns credited.
CREATE OR REPLACE FUNCTION public.jos_sale_outstanding(_sale uuid)
RETURNS numeric LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public AS $$
  SELECT s.total
       - COALESCE((SELECT SUM(amount) FROM jos_payments p WHERE p.sale_id = s.id AND p.status <> 'reversed'), 0)
       - COALESCE((SELECT SUM(total_credit) FROM jos_sales_returns r WHERE r.sale_id = s.id AND r.refund_account IS NULL), 0)
    FROM jos_sales s WHERE s.id = _sale AND s.status = 'posted';
$$;
REVOKE ALL ON FUNCTION public.jos_sale_outstanding(uuid) FROM PUBLIC, anon, authenticated;


-- New sale. _lines: [{"item_id","qty","unit_price"}]. Stock leaves the Jos
-- Store here and only here (dispatch is a record), under a per-item lock.
-- A repeated _client_ref returns the first sale instead of posting again.
-- Walk-in buyers (no customer) must pay the whole total now.
CREATE OR REPLACE FUNCTION public.jos_create_sale(_factory uuid, _client_ref text, _date date, _customer uuid,
  _customer_name text, _discount numeric, _note text, _lines jsonb,
  _amount_paid numeric DEFAULT 0, _method text DEFAULT 'cash', _account text DEFAULT 'cash', _reference_no text DEFAULT NULL)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE v_id uuid; v_ref text; l jsonb; v_item uuid; v_qty numeric; v_price numeric; v_sub numeric := 0;
        v_total numeric; v_name text; c jos_customers%ROWTYPE; v_bal numeric;
BEGIN
  PERFORM public.jos_require(_factory, 'sales', true);
  IF trim(COALESCE(_client_ref, '')) = '' THEN RAISE EXCEPTION 'client_ref is required'; END IF;
  v_id := (SELECT id FROM jos_sales WHERE factory_id = _factory AND client_ref = _client_ref);
  IF v_id IS NOT NULL THEN RETURN v_id; END IF;
  IF jsonb_array_length(COALESCE(_lines, '[]')) = 0 THEN RAISE EXCEPTION 'Add at least one product'; END IF;
  IF _date > current_date THEN RAISE EXCEPTION 'Sale date cannot be in the future'; END IF;
  IF _customer IS NOT NULL THEN
    SELECT * INTO c FROM jos_customers WHERE id = _customer AND factory_id = _factory AND active;
    IF NOT FOUND THEN RAISE EXCEPTION 'Customer not found in this factory'; END IF;
    v_name := c.name;
  ELSE
    v_name := COALESCE(NULLIF(trim(_customer_name), ''), 'Walk-in customer');
  END IF;

  v_ref := public.jos_next_ref(_factory, 'SAL');
  INSERT INTO jos_sales (factory_id, ref, client_ref, sale_date, customer_id, customer_name, discount, note, created_by)
  VALUES (_factory, v_ref, _client_ref, COALESCE(_date, current_date), _customer, v_name, COALESCE(_discount, 0), _note, auth.uid())
  RETURNING id INTO v_id;
  FOR l IN SELECT * FROM jsonb_array_elements(_lines) LOOP
    v_item := (l->>'item_id')::uuid; v_qty := (l->>'qty')::numeric; v_price := (l->>'unit_price')::numeric;
    IF v_qty IS NULL OR v_qty <= 0 THEN RAISE EXCEPTION 'Quantities must be above zero'; END IF;
    IF v_price IS NULL OR v_price < 0 THEN RAISE EXCEPTION 'Price cannot be negative'; END IF;
    IF public.jos_item_kind(_factory, v_item) <> 'finished' THEN RAISE EXCEPTION 'Only finished goods can be sold'; END IF;
    INSERT INTO jos_sale_lines (sale_id, item_id, qty, unit_price, line_total) VALUES (v_id, v_item, v_qty, v_price, round(v_qty * v_price, 2));
    PERFORM public.jos_move(_factory, v_ref, _date, v_item, 'store', -v_qty, (SELECT unit_cost FROM jos_items WHERE id = v_item),
      'sale', 'sale', v_id, v_name, NULL);
    v_sub := v_sub + round(v_qty * v_price, 2);
  END LOOP;
  IF COALESCE(_discount, 0) > v_sub THEN RAISE EXCEPTION 'Discount is larger than the sale'; END IF;
  v_total := v_sub - COALESCE(_discount, 0);
  UPDATE jos_sales SET subtotal = v_sub, total = v_total WHERE id = v_id;

  IF COALESCE(_amount_paid, 0) > v_total THEN RAISE EXCEPTION 'Amount paid is more than the sale total'; END IF;
  IF _customer IS NULL AND COALESCE(_amount_paid, 0) < v_total THEN
    RAISE EXCEPTION 'A walk-in sale must be paid in full; pick a customer to sell on credit';
  END IF;
  IF _customer IS NOT NULL AND c.credit_limit > 0 THEN
    v_bal := (SELECT balance FROM public.jos_customer_balance_raw(_customer));
    IF v_bal + v_total - COALESCE(_amount_paid, 0) > c.credit_limit THEN
      RAISE EXCEPTION 'This sale takes % over the credit limit (%)', c.name, c.credit_limit;
    END IF;
  END IF;
  IF COALESCE(_amount_paid, 0) > 0 THEN
    PERFORM public.jos_insert_payment(_factory, _date, _customer, v_id, v_name, _amount_paid, _method, _account, _reference_no, 'Paid at sale ' || v_ref);
  END IF;
  PERFORM public.jos_audit(_factory, 'sales', 'jos_create_sale', 'jos_sales', v_id, v_ref,
    jsonb_build_object('customer', v_name, 'lines', _lines, 'discount', _discount, 'total', v_total, 'paid', _amount_paid));
  RETURN v_id;
END;
$$;

-- Customer balance from the ledger rows (no stored running balance to drift).
CREATE OR REPLACE FUNCTION public.jos_customer_balance_raw(_customer uuid)
RETURNS TABLE (sales numeric, payments numeric, returns_credit numeric, balance numeric)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public AS $$
  WITH c AS (SELECT * FROM jos_customers WHERE id = _customer),
  s AS (SELECT COALESCE(SUM(total), 0) v FROM jos_sales WHERE customer_id = _customer AND status = 'posted'),
  p AS (SELECT COALESCE(SUM(amount), 0) v FROM jos_payments WHERE customer_id = _customer AND status <> 'reversed'),
  r AS (SELECT COALESCE(SUM(rt.total_credit), 0) v FROM jos_sales_returns rt JOIN jos_sales s2 ON s2.id = rt.sale_id
         WHERE s2.customer_id = _customer AND rt.refund_account IS NULL)
  SELECT s.v, p.v, r.v, c.opening_balance + s.v - p.v - r.v FROM c, s, p, r;
$$;
REVOKE ALL ON FUNCTION public.jos_customer_balance_raw(uuid) FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION public.jos_insert_payment(_factory uuid, _date date, _customer uuid, _sale uuid, _payer text,
  _amount numeric, _method text, _account text, _reference_no text, _note text)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE v_id uuid := gen_random_uuid(); v_ref text;
BEGIN
  IF COALESCE(_amount, 0) <= 0 THEN RAISE EXCEPTION 'Amount must be above zero'; END IF;
  IF _method NOT IN ('cash','transfer','pos','cheque') THEN RAISE EXCEPTION 'Unknown payment method %', _method; END IF;
  IF _account NOT IN ('cash','bank') THEN RAISE EXCEPTION 'Account must be cash or bank'; END IF;
  v_ref := public.jos_next_ref(_factory, 'PAY');
  INSERT INTO jos_payments (id, factory_id, ref, payment_date, customer_id, sale_id, payer_name, amount, method, account,
    reference_no, note, received_by)
  VALUES (v_id, _factory, v_ref, COALESCE(_date, current_date), _customer, _sale, _payer, _amount, _method, _account,
    _reference_no, _note, auth.uid());
  PERFORM public.jos_cash(_factory, v_ref, _date, _account, _amount, 'payment', v_id, 'Payment from ' || _payer);
  PERFORM public.jos_audit(_factory, 'sales', 'jos_payment', 'jos_payments', v_id, v_ref,
    jsonb_build_object('payer', _payer, 'amount', _amount, 'method', _method, 'account', _account, 'sale_id', _sale));
  RETURN v_id;
END;
$$;
REVOKE ALL ON FUNCTION public.jos_insert_payment(uuid, date, uuid, uuid, text, numeric, text, text, text, text) FROM PUBLIC, anon, authenticated;

-- A later payment (Sales or Accounting). Against one sale it can't exceed
-- what is still owed on it; on account it can't exceed the customer balance.
CREATE OR REPLACE FUNCTION public.jos_record_payment(_factory uuid, _date date, _customer uuid, _sale uuid,
  _amount numeric, _method text, _account text, _reference_no text, _note text)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE c jos_customers%ROWTYPE; s jos_sales%ROWTYPE; v_owed numeric; v_payer text;
BEGIN
  IF NOT (public.jos_can(auth.uid(), _factory, 'sales', true) OR public.jos_can(auth.uid(), _factory, 'accounting', true)) THEN
    RAISE EXCEPTION 'You do not have posting access to Jos sales or accounting' USING ERRCODE = '42501';
  END IF;
  IF _date > current_date THEN RAISE EXCEPTION 'Payment date cannot be in the future'; END IF;
  IF _sale IS NOT NULL THEN
    SELECT * INTO s FROM jos_sales WHERE id = _sale AND factory_id = _factory FOR UPDATE;
    IF NOT FOUND OR s.status <> 'posted' THEN RAISE EXCEPTION 'Sale not found or voided'; END IF;
    v_owed := public.jos_sale_outstanding(_sale);
    IF _amount > v_owed THEN RAISE EXCEPTION 'Only % is still owed on %', v_owed, s.ref; END IF;
    _customer := s.customer_id; v_payer := s.customer_name;
  ELSE
    IF _customer IS NULL THEN RAISE EXCEPTION 'Pick a customer or a sale'; END IF;
    SELECT * INTO c FROM jos_customers WHERE id = _customer AND factory_id = _factory FOR UPDATE;
    IF NOT FOUND THEN RAISE EXCEPTION 'Customer not found in this factory'; END IF;
    v_owed := (SELECT balance FROM public.jos_customer_balance_raw(_customer));
    IF _amount > v_owed THEN RAISE EXCEPTION '% owes only %', c.name, v_owed; END IF;
    v_payer := c.name;
  END IF;
  RETURN public.jos_insert_payment(_factory, _date, _customer, _sale, v_payer, _amount, _method, _account, _reference_no, _note);
END;
$$;

CREATE OR REPLACE FUNCTION public.jos_verify_payment(_id uuid)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE p jos_payments%ROWTYPE;
BEGIN
  SELECT * INTO p FROM jos_payments WHERE id = _id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Payment not found'; END IF;
  PERFORM public.jos_require(p.factory_id, 'accounting', true);
  IF p.status <> 'recorded' THEN RAISE EXCEPTION 'This payment is already %', p.status; END IF;
  UPDATE jos_payments SET status = 'verified', verified_by = auth.uid(), verified_at = now() WHERE id = _id;
  PERFORM public.jos_audit(p.factory_id, 'accounting', 'jos_verify_payment', 'jos_payments', _id, p.ref,
    jsonb_build_object('status', 'verified'), jsonb_build_object('status', p.status));
END;
$$;

CREATE OR REPLACE FUNCTION public.jos_reverse_payment(_id uuid, _reason text)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE p jos_payments%ROWTYPE;
BEGIN
  SELECT * INTO p FROM jos_payments WHERE id = _id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Payment not found'; END IF;
  PERFORM public.jos_require(p.factory_id, 'accounting', true);
  IF p.status = 'reversed' THEN RAISE EXCEPTION 'Already reversed'; END IF;
  IF trim(COALESCE(_reason, '')) = '' THEN RAISE EXCEPTION 'A reason is required'; END IF;
  UPDATE jos_payments SET status = 'reversed', reversed_by = auth.uid(), reversed_at = now(), reversal_reason = _reason WHERE id = _id;
  PERFORM public.jos_cash(p.factory_id, p.ref, current_date, p.account, -p.amount, 'payment_reversal', p.id, 'Reversed: ' || _reason);
  PERFORM public.jos_audit(p.factory_id, 'accounting', 'jos_reverse_payment', 'jos_payments', _id, p.ref,
    jsonb_build_object('status', 'reversed', 'reason', _reason), jsonb_build_object('status', p.status, 'amount', p.amount));
END;
$$;

-- Void a whole sale (Chairman/Admin): stock goes back; payments on it must
-- be reversed first, so money and goods never disagree.
CREATE OR REPLACE FUNCTION public.jos_void_sale(_id uuid, _reason text)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE s jos_sales%ROWTYPE; l record; v_ret numeric;
BEGIN
  SELECT * INTO s FROM jos_sales WHERE id = _id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Sale not found'; END IF;
  IF NOT public.is_factory_switcher(auth.uid()) OR s.factory_id <> public.jos_factory_id() THEN
    RAISE EXCEPTION 'Only the Chairman or Admin can void a sale' USING ERRCODE = '42501';
  END IF;
  IF s.status <> 'posted' THEN RAISE EXCEPTION 'Already voided'; END IF;
  IF trim(COALESCE(_reason, '')) = '' THEN RAISE EXCEPTION 'A reason is required'; END IF;
  IF EXISTS (SELECT 1 FROM jos_payments WHERE sale_id = _id AND status <> 'reversed') THEN
    RAISE EXCEPTION 'Reverse the payments on % first (Accounting › Payments Received)', s.ref;
  END IF;
  IF EXISTS (SELECT 1 FROM jos_sales_returns WHERE sale_id = _id) THEN
    RAISE EXCEPTION '% already has returns; record a return for the rest instead', s.ref;
  END IF;
  FOR l IN SELECT * FROM jos_sale_lines WHERE sale_id = _id LOOP
    PERFORM public.jos_move(s.factory_id, s.ref, current_date, l.item_id, 'store', l.qty,
      (SELECT unit_cost FROM jos_items WHERE id = l.item_id), 'sale_void', 'sale', s.id, s.customer_name, 'Void: ' || _reason);
  END LOOP;
  UPDATE jos_sales SET status = 'voided', voided_by = auth.uid(), voided_at = now(), void_reason = _reason WHERE id = _id;
  PERFORM public.jos_audit(s.factory_id, 'sales', 'jos_void_sale', 'jos_sales', _id, s.ref,
    jsonb_build_object('status', 'voided', 'reason', _reason), jsonb_build_object('status', s.status, 'total', s.total));
END;
$$;

CREATE TABLE IF NOT EXISTS public.jos_dispatches (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  factory_id uuid NOT NULL REFERENCES public.factories(id),
  ref text NOT NULL UNIQUE,
  sale_id uuid NOT NULL UNIQUE REFERENCES public.jos_sales(id),
  dispatch_date date NOT NULL,
  vehicle text,
  driver text,
  destination text,
  note text,
  created_by uuid REFERENCES auth.users(id),
  created_at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS jos_disp_f_idx ON public.jos_dispatches (factory_id, dispatch_date);

-- Dispatch is a record of the goods leaving; stock already left at the sale.
CREATE OR REPLACE FUNCTION public.jos_dispatch_sale(_sale uuid, _date date, _vehicle text, _driver text, _destination text, _note text)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE s jos_sales%ROWTYPE; v_id uuid := gen_random_uuid(); v_ref text;
BEGIN
  SELECT * INTO s FROM jos_sales WHERE id = _sale FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Sale not found'; END IF;
  PERFORM public.jos_require(s.factory_id, 'sales', true);
  IF s.status <> 'posted' THEN RAISE EXCEPTION 'Voided sales cannot be dispatched'; END IF;
  IF s.dispatch_status = 'dispatched' THEN RAISE EXCEPTION '% is already dispatched', s.ref; END IF;
  v_ref := public.jos_next_ref(s.factory_id, 'DSP');
  INSERT INTO jos_dispatches (id, factory_id, ref, sale_id, dispatch_date, vehicle, driver, destination, note, created_by)
  VALUES (v_id, s.factory_id, v_ref, _sale, COALESCE(_date, current_date), _vehicle, _driver, _destination, _note, auth.uid());
  UPDATE jos_sales SET dispatch_status = 'dispatched' WHERE id = _sale;
  PERFORM public.jos_audit(s.factory_id, 'sales', 'jos_dispatch', 'jos_dispatches', v_id, v_ref,
    jsonb_build_object('sale', s.ref, 'vehicle', _vehicle, 'driver', _driver));
  RETURN v_id;
END;
$$;

-- Customer returns: goods back into the Store, credit on account or refund.
-- _lines: [{"sale_line_id","qty"}]; never more than sold less already returned.
CREATE OR REPLACE FUNCTION public.jos_sales_return(_sale uuid, _date date, _reason text, _lines jsonb, _refund_account text DEFAULT NULL)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE s jos_sales%ROWTYPE; v_id uuid := gen_random_uuid(); v_ref text; l jsonb; sl jos_sale_lines%ROWTYPE;
        v_qty numeric; v_done numeric; v_credit numeric := 0; v_unit numeric;
BEGIN
  SELECT * INTO s FROM jos_sales WHERE id = _sale FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Sale not found'; END IF;
  PERFORM public.jos_require(s.factory_id, 'sales', true);
  IF s.status <> 'posted' THEN RAISE EXCEPTION 'Voided sales cannot take returns'; END IF;
  IF trim(COALESCE(_reason, '')) = '' THEN RAISE EXCEPTION 'A reason is required'; END IF;
  IF s.customer_id IS NULL AND _refund_account IS NULL THEN RAISE EXCEPTION 'A walk-in return must be refunded (cash or bank)'; END IF;
  v_ref := public.jos_next_ref(s.factory_id, 'SRT');
  INSERT INTO jos_sales_returns (id, factory_id, ref, sale_id, return_date, reason, refund_account, created_by)
  VALUES (v_id, s.factory_id, v_ref, _sale, COALESCE(_date, current_date), _reason, _refund_account, auth.uid());
  FOR l IN SELECT * FROM jsonb_array_elements(COALESCE(_lines, '[]')) LOOP
    SELECT * INTO sl FROM jos_sale_lines WHERE id = (l->>'sale_line_id')::uuid AND sale_id = _sale;
    IF NOT FOUND THEN RAISE EXCEPTION 'Line is not on this sale'; END IF;
    v_qty := (l->>'qty')::numeric;
    IF v_qty IS NULL OR v_qty <= 0 THEN CONTINUE; END IF;
    v_done := COALESCE((SELECT SUM(qty) FROM jos_sales_return_lines WHERE sale_line_id = sl.id), 0);
    IF v_done + v_qty > sl.qty THEN RAISE EXCEPTION 'Only % can still be returned on this line', sl.qty - v_done; END IF;
    -- Net of the sale's discount, spread over its lines.
    v_unit := CASE WHEN s.subtotal > 0 THEN round(sl.unit_price * s.total / s.subtotal, 2) ELSE 0 END;
    INSERT INTO jos_sales_return_lines (return_id, sale_line_id, item_id, qty, unit_price) VALUES (v_id, sl.id, sl.item_id, v_qty, v_unit);
    PERFORM public.jos_move(s.factory_id, v_ref, _date, sl.item_id, 'store', v_qty,
      (SELECT unit_cost FROM jos_items WHERE id = sl.item_id), 'sales_return', 'sales_return', v_id, s.customer_name, _reason);
    v_credit := v_credit + round(v_qty * v_unit, 2);
  END LOOP;
  IF v_credit = 0 AND NOT EXISTS (SELECT 1 FROM jos_sales_return_lines WHERE return_id = v_id) THEN
    RAISE EXCEPTION 'Enter at least one quantity to return';
  END IF;
  UPDATE jos_sales_returns SET total_credit = v_credit WHERE id = v_id;
  IF _refund_account IS NOT NULL AND v_credit > 0 THEN
    PERFORM public.jos_cash(s.factory_id, v_ref, _date, _refund_account, -v_credit, 'refund', v_id, 'Refund to ' || s.customer_name);
  END IF;
  PERFORM public.jos_audit(s.factory_id, 'sales', 'jos_sales_return', 'jos_sales_returns', v_id, v_ref,
    jsonb_build_object('sale', s.ref, 'lines', _lines, 'credit', v_credit, 'refund_account', _refund_account));
  RETURN v_id;
END;
$$;

CREATE OR REPLACE FUNCTION public.jos_customer_balances(_factory uuid)
RETURNS TABLE (customer_id uuid, code text, name text, kind text, phone text, opening_balance numeric, credit_limit numeric,
               sales numeric, payments numeric, returns_credit numeric, balance numeric, last_sale date, last_payment date)
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public AS $$
#variable_conflict use_column
BEGIN
  IF NOT public.jos_can_any(auth.uid(), _factory, ARRAY['sales','accounting']) THEN
    RAISE EXCEPTION 'No access to Jos customer accounts' USING ERRCODE = '42501';
  END IF;
  RETURN QUERY
  SELECT c.id, c.code, c.name, c.kind, c.phone, c.opening_balance, c.credit_limit, b.sales, b.payments, b.returns_credit, b.balance,
         (SELECT max(sale_date) FROM jos_sales WHERE customer_id = c.id AND status = 'posted'),
         (SELECT max(payment_date) FROM jos_payments WHERE customer_id = c.id AND status <> 'reversed')
    FROM jos_customers c, LATERAL public.jos_customer_balance_raw(c.id) b
   WHERE c.factory_id = _factory ORDER BY c.name;
END;
$$;
GRANT EXECUTE ON FUNCTION public.jos_customer_balances(uuid) TO authenticated;

CREATE TABLE IF NOT EXISTS public.jos_daily_closings (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  factory_id uuid NOT NULL REFERENCES public.factories(id),
  closing_date date NOT NULL,
  sales_count int NOT NULL,
  sales_total numeric(14,2) NOT NULL,
  cash_received numeric(14,2) NOT NULL,
  other_received numeric(14,2) NOT NULL,
  cash_counted numeric(14,2) NOT NULL,
  variance numeric(14,2) NOT NULL,
  note text,
  closed_by uuid REFERENCES auth.users(id),
  closed_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE (factory_id, closing_date)
);

-- Sales closes a day: totals are computed here, not typed.
CREATE OR REPLACE FUNCTION public.jos_close_sales_day(_factory uuid, _date date, _cash_counted numeric, _note text)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE v_id uuid := gen_random_uuid(); v_cnt int; v_tot numeric; v_cash numeric; v_other numeric;
BEGIN
  PERFORM public.jos_require(_factory, 'sales', true);
  IF EXISTS (SELECT 1 FROM jos_daily_closings WHERE factory_id = _factory AND closing_date = _date) THEN
    RAISE EXCEPTION '% is already closed', _date;
  END IF;
  v_cnt := (SELECT count(*) FROM jos_sales WHERE factory_id = _factory AND sale_date = _date AND status = 'posted');
  v_tot := (SELECT COALESCE(SUM(total), 0) FROM jos_sales WHERE factory_id = _factory AND sale_date = _date AND status = 'posted');
  v_cash := (SELECT COALESCE(SUM(amount), 0) FROM jos_payments WHERE factory_id = _factory AND payment_date = _date
              AND status <> 'reversed' AND method = 'cash');
  v_other := (SELECT COALESCE(SUM(amount), 0) FROM jos_payments WHERE factory_id = _factory AND payment_date = _date
              AND status <> 'reversed' AND method <> 'cash');
  INSERT INTO jos_daily_closings (id, factory_id, closing_date, sales_count, sales_total, cash_received, other_received,
    cash_counted, variance, note, closed_by)
  VALUES (v_id, _factory, _date, v_cnt, v_tot, v_cash, v_other, COALESCE(_cash_counted, 0), COALESCE(_cash_counted, 0) - v_cash, _note, auth.uid());
  PERFORM public.jos_audit(_factory, 'sales', 'jos_close_day', 'jos_daily_closings', v_id, _date::text,
    jsonb_build_object('sales_total', v_tot, 'cash_received', v_cash, 'cash_counted', _cash_counted));
  RETURN v_id;
END;
$$;

-- 10. Accounting --------------------------------------------------------------
CREATE TABLE IF NOT EXISTS public.jos_expense_categories (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  factory_id uuid NOT NULL REFERENCES public.factories(id),
  name text NOT NULL,
  active boolean NOT NULL DEFAULT true,
  created_at timestamptz NOT NULL DEFAULT now()
);
CREATE UNIQUE INDEX IF NOT EXISTS jos_expcat_uq ON public.jos_expense_categories (factory_id, lower(trim(name)));

-- Category names only, copied from Kubwa (no amounts).
INSERT INTO public.jos_expense_categories (factory_id, name)
SELECT DISTINCT public.jos_factory_id(), trim(e.name)
  FROM public.expense_categories e
 WHERE e.factory_id = (SELECT id FROM public.factories WHERE code = 'water')
   AND trim(COALESCE(e.name, '')) <> ''
ON CONFLICT DO NOTHING;

CREATE TABLE IF NOT EXISTS public.jos_expenses (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  factory_id uuid NOT NULL REFERENCES public.factories(id),
  ref text NOT NULL UNIQUE,
  expense_date date NOT NULL,
  category_id uuid NOT NULL REFERENCES public.jos_expense_categories(id),
  description text NOT NULL,
  paid_to text,
  amount numeric(14,2) NOT NULL CHECK (amount > 0),
  account text NOT NULL CHECK (account IN ('cash','bank')),
  status text NOT NULL DEFAULT 'posted' CHECK (status IN ('posted','reversed')),
  created_by uuid REFERENCES auth.users(id),
  created_at timestamptz NOT NULL DEFAULT now(),
  reversed_by uuid REFERENCES auth.users(id),
  reversed_at timestamptz,
  reversal_reason text
);
CREATE INDEX IF NOT EXISTS jos_exp_f_idx ON public.jos_expenses (factory_id, expense_date, status);

CREATE OR REPLACE FUNCTION public.jos_save_expense_category(_factory uuid, _id uuid, _name text, _active boolean DEFAULT true)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE v_id uuid;
BEGIN
  PERFORM public.jos_require(_factory, 'accounting', true);
  IF trim(COALESCE(_name, '')) = '' THEN RAISE EXCEPTION 'Name is required'; END IF;
  IF _id IS NULL THEN
    INSERT INTO jos_expense_categories (factory_id, name) VALUES (_factory, trim(_name)) RETURNING id INTO v_id;
  ELSE
    UPDATE jos_expense_categories SET name = trim(_name), active = COALESCE(_active, active)
     WHERE id = _id AND factory_id = _factory RETURNING id INTO v_id;
    IF v_id IS NULL THEN RAISE EXCEPTION 'Category not found'; END IF;
  END IF;
  PERFORM public.jos_audit(_factory, 'accounting', 'jos_expense_category', 'jos_expense_categories', v_id, NULL,
    jsonb_build_object('name', _name, 'active', _active));
  RETURN v_id;
END;
$$;

CREATE OR REPLACE FUNCTION public.jos_record_expense(_factory uuid, _date date, _category uuid, _description text,
  _paid_to text, _amount numeric, _account text)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE v_id uuid := gen_random_uuid(); v_ref text;
BEGIN
  PERFORM public.jos_require(_factory, 'accounting', true);
  IF NOT EXISTS (SELECT 1 FROM jos_expense_categories WHERE id = _category AND factory_id = _factory) THEN
    RAISE EXCEPTION 'Pick an expense category';
  END IF;
  IF COALESCE(_amount, 0) <= 0 THEN RAISE EXCEPTION 'Amount must be above zero'; END IF;
  IF trim(COALESCE(_description, '')) = '' THEN RAISE EXCEPTION 'Description is required'; END IF;
  IF _date > current_date THEN RAISE EXCEPTION 'Expense date cannot be in the future'; END IF;
  v_ref := public.jos_next_ref(_factory, 'EXP');
  INSERT INTO jos_expenses (id, factory_id, ref, expense_date, category_id, description, paid_to, amount, account, created_by)
  VALUES (v_id, _factory, v_ref, COALESCE(_date, current_date), _category, trim(_description), _paid_to, _amount, _account, auth.uid());
  PERFORM public.jos_cash(_factory, v_ref, _date, _account, -_amount, 'expense', v_id, _description);
  PERFORM public.jos_audit(_factory, 'accounting', 'jos_expense', 'jos_expenses', v_id, v_ref,
    jsonb_build_object('amount', _amount, 'account', _account, 'description', _description));
  RETURN v_id;
END;
$$;

CREATE OR REPLACE FUNCTION public.jos_reverse_expense(_id uuid, _reason text)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE e jos_expenses%ROWTYPE;
BEGIN
  SELECT * INTO e FROM jos_expenses WHERE id = _id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Expense not found'; END IF;
  PERFORM public.jos_require(e.factory_id, 'accounting', true);
  IF e.status = 'reversed' THEN RAISE EXCEPTION 'Already reversed'; END IF;
  IF trim(COALESCE(_reason, '')) = '' THEN RAISE EXCEPTION 'A reason is required'; END IF;
  UPDATE jos_expenses SET status = 'reversed', reversed_by = auth.uid(), reversed_at = now(), reversal_reason = _reason WHERE id = _id;
  PERFORM public.jos_cash(e.factory_id, e.ref, current_date, e.account, e.amount, 'expense_reversal', e.id, 'Reversed: ' || _reason);
  PERFORM public.jos_audit(e.factory_id, 'accounting', 'jos_reverse_expense', 'jos_expenses', _id, e.ref,
    jsonb_build_object('reason', _reason), jsonb_build_object('status', e.status, 'amount', e.amount));
END;
$$;

-- Manual cash/bank entries: deposit (cash -> bank), withdrawal (bank ->
-- cash), other money in / out.
CREATE OR REPLACE FUNCTION public.jos_cash_entry(_factory uuid, _date date, _kind text, _account text, _amount numeric, _description text)
RETURNS text LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE v_ref text;
BEGIN
  PERFORM public.jos_require(_factory, 'accounting', true);
  IF COALESCE(_amount, 0) <= 0 THEN RAISE EXCEPTION 'Amount must be above zero'; END IF;
  IF trim(COALESCE(_description, '')) = '' THEN RAISE EXCEPTION 'Description is required'; END IF;
  v_ref := public.jos_next_ref(_factory, 'CSH');
  IF _kind = 'deposit' THEN
    PERFORM public.jos_cash(_factory, v_ref, _date, 'cash', -_amount, 'deposit', NULL, _description);
    PERFORM public.jos_cash(_factory, v_ref, _date, 'bank', _amount, 'deposit', NULL, _description);
  ELSIF _kind = 'withdrawal' THEN
    PERFORM public.jos_cash(_factory, v_ref, _date, 'bank', -_amount, 'withdrawal', NULL, _description);
    PERFORM public.jos_cash(_factory, v_ref, _date, 'cash', _amount, 'withdrawal', NULL, _description);
  ELSIF _kind IN ('other_in','other_out') THEN
    IF _account NOT IN ('cash','bank') THEN RAISE EXCEPTION 'Account must be cash or bank'; END IF;
    PERFORM public.jos_cash(_factory, v_ref, _date, _account, CASE WHEN _kind = 'other_in' THEN _amount ELSE -_amount END,
      _kind, NULL, _description);
  ELSE
    RAISE EXCEPTION 'Unknown entry type %', _kind;
  END IF;
  PERFORM public.jos_audit(_factory, 'accounting', 'jos_cash_entry', 'jos_cash_book', NULL, v_ref,
    jsonb_build_object('kind', _kind, 'account', _account, 'amount', _amount, 'description', _description));
  RETURN v_ref;
END;
$$;

CREATE TABLE IF NOT EXISTS public.jos_reconciliations (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  factory_id uuid NOT NULL REFERENCES public.factories(id),
  recon_date date NOT NULL,
  account text NOT NULL CHECK (account IN ('cash','bank')),
  book_balance numeric(14,2) NOT NULL,
  actual_balance numeric(14,2) NOT NULL,
  variance numeric(14,2) NOT NULL,
  sales_total numeric(14,2) NOT NULL,
  payments_total numeric(14,2) NOT NULL,
  note text,
  reconciled_by uuid REFERENCES auth.users(id),
  created_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE (factory_id, recon_date, account)
);

CREATE OR REPLACE FUNCTION public.jos_reconcile(_factory uuid, _date date, _account text, _actual numeric, _note text)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE v_id uuid := gen_random_uuid(); v_book numeric; v_sales numeric; v_pay numeric;
BEGIN
  PERFORM public.jos_require(_factory, 'accounting', true);
  IF _account NOT IN ('cash','bank') THEN RAISE EXCEPTION 'Account must be cash or bank'; END IF;
  IF EXISTS (SELECT 1 FROM jos_reconciliations WHERE factory_id = _factory AND recon_date = _date AND account = _account) THEN
    RAISE EXCEPTION '% % is already reconciled', _account, _date;
  END IF;
  v_book := (SELECT COALESCE(SUM(amount), 0) FROM jos_cash_book WHERE factory_id = _factory AND account = _account AND entry_date <= _date);
  v_sales := (SELECT COALESCE(SUM(total), 0) FROM jos_sales WHERE factory_id = _factory AND sale_date = _date AND status = 'posted');
  v_pay := (SELECT COALESCE(SUM(amount), 0) FROM jos_payments WHERE factory_id = _factory AND payment_date = _date AND status <> 'reversed');
  INSERT INTO jos_reconciliations (id, factory_id, recon_date, account, book_balance, actual_balance, variance, sales_total, payments_total, note, reconciled_by)
  VALUES (v_id, _factory, _date, _account, v_book, COALESCE(_actual, 0), COALESCE(_actual, 0) - v_book, v_sales, v_pay, _note, auth.uid());
  PERFORM public.jos_audit(_factory, 'accounting', 'jos_reconcile', 'jos_reconciliations', v_id, _date::text,
    jsonb_build_object('account', _account, 'book', v_book, 'actual', _actual));
  RETURN v_id;
END;
$$;

-- 11. Dashboard and audit -----------------------------------------------------
CREATE OR REPLACE FUNCTION public.jos_dashboard(_factory uuid, _day date DEFAULT current_date)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public AS $$
DECLARE v jsonb; v_fin boolean;
BEGIN
  IF NOT public.jos_can(auth.uid(), _factory, NULL, false) THEN
    RAISE EXCEPTION 'No access to this factory' USING ERRCODE = '42501';
  END IF;
  v_fin := public.jos_can_any(auth.uid(), _factory, ARRAY['sales','accounting']);
  WITH bal AS (
    SELECT i.kind, m.location, SUM(m.qty) q, SUM(m.qty * i.unit_cost) val
      FROM jos_stock_movements m JOIN jos_items i ON i.id = m.item_id
     WHERE m.factory_id = _factory GROUP BY i.kind, m.location)
  SELECT jsonb_build_object(
    'raw_qty', COALESCE((SELECT SUM(q) FROM bal WHERE kind = 'raw' AND location = 'store'), 0),
    'raw_value', COALESCE((SELECT SUM(val) FROM bal WHERE kind = 'raw' AND location = 'store'), 0),
    'packaging_qty', COALESCE((SELECT SUM(q) FROM bal WHERE kind = 'packaging' AND location = 'store'), 0),
    'packaging_value', COALESCE((SELECT SUM(val) FROM bal WHERE kind = 'packaging' AND location = 'store'), 0),
    'finished_qty', COALESCE((SELECT SUM(q) FROM bal WHERE kind = 'finished' AND location = 'store'), 0),
    'finished_in_hall', COALESCE((SELECT SUM(q) FROM bal WHERE kind = 'finished' AND location = 'production'), 0),
    'output_good', COALESCE((SELECT SUM(good_qty) FROM jos_production_runs WHERE factory_id = _factory AND production_date = _day AND status <> 'rejected'), 0),
    'output_damaged', COALESCE((SELECT SUM(damaged_qty) FROM jos_production_runs WHERE factory_id = _factory AND production_date = _day AND status <> 'rejected'), 0),
    'output_loss', COALESCE((SELECT SUM(loss_qty) FROM jos_production_runs WHERE factory_id = _factory AND production_date = _day AND status <> 'rejected'), 0),
    'pending_requests', (SELECT count(*) FROM jos_material_requests WHERE factory_id = _factory AND status IN ('pending','approved')),
    'pending_runs', (SELECT count(*) FROM jos_production_runs WHERE factory_id = _factory AND status = 'submitted'),
    'pending_adjustments', (SELECT count(*) FROM jos_stock_adjustments WHERE factory_id = _factory AND status = 'pending'),
    'show_money', v_fin,
    'sales_today', CASE WHEN v_fin THEN COALESCE((SELECT SUM(total) FROM jos_sales WHERE factory_id = _factory AND sale_date = _day AND status = 'posted'), 0) END,
    'sales_count_today', CASE WHEN v_fin THEN (SELECT count(*) FROM jos_sales WHERE factory_id = _factory AND sale_date = _day AND status = 'posted') END,
    'payments_today', CASE WHEN v_fin THEN COALESCE((SELECT SUM(amount) FROM jos_payments WHERE factory_id = _factory AND payment_date = _day AND status <> 'reversed'), 0) END,
    'expenses_today', CASE WHEN v_fin THEN COALESCE((SELECT SUM(amount) FROM jos_expenses WHERE factory_id = _factory AND expense_date = _day AND status = 'posted'), 0) END,
    'outstanding', CASE WHEN v_fin THEN COALESCE((SELECT SUM(b.balance) FROM jos_customers c, LATERAL public.jos_customer_balance_raw(c.id) b WHERE c.factory_id = _factory AND b.balance > 0), 0) END,
    'cash_balance', CASE WHEN v_fin THEN COALESCE((SELECT SUM(amount) FROM jos_cash_book WHERE factory_id = _factory AND account = 'cash'), 0) END,
    'bank_balance', CASE WHEN v_fin THEN COALESCE((SELECT SUM(amount) FROM jos_cash_book WHERE factory_id = _factory AND account = 'bank'), 0) END
  ) INTO v;
  RETURN v;
END;
$$;
GRANT EXECUTE ON FUNCTION public.jos_dashboard(uuid, date) TO authenticated;

-- Jos audit trail (audit_logs RLS shows it only to Admin/auditor; Jos
-- Chairman/Admin read it here, filtered to Jos).
CREATE OR REPLACE FUNCTION public.jos_audit_log(_factory uuid, _from date, _to date, _limit int DEFAULT 500)
RETURNS TABLE (id uuid, created_at timestamptz, user_name text, action text, entity text, entity_id text,
               department text, ref text, old_value jsonb, new_value jsonb)
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public AS $$
#variable_conflict use_column
BEGIN
  IF NOT public.is_factory_switcher(auth.uid()) OR _factory <> public.jos_factory_id() THEN
    RAISE EXCEPTION 'Only the Chairman or Admin can read the Jos audit log' USING ERRCODE = '42501';
  END IF;
  RETURN QUERY
  SELECT a.id, a.created_at, COALESCE(p.full_name, p.email), a.action, a.entity, a.entity_id,
         a.new_value->>'department', a.new_value->>'ref', a.old_value, a.new_value
    FROM audit_logs a LEFT JOIN profiles p ON p.id = a.user_id
   WHERE a.factory_id = _factory AND a.created_at::date BETWEEN _from AND _to
   ORDER BY a.created_at DESC LIMIT LEAST(COALESCE(_limit, 500), 5000);
END;
$$;
GRANT EXECUTE ON FUNCTION public.jos_audit_log(uuid, date, date, int) TO authenticated;

-- Names of the people on Jos records (profiles RLS shows only one's own).
CREATE OR REPLACE FUNCTION public.jos_user_names(_factory uuid)
RETURNS TABLE (id uuid, name text)
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public AS $$
#variable_conflict use_column
BEGIN
  IF NOT public.jos_can(auth.uid(), _factory, NULL, false) THEN RETURN; END IF;
  RETURN QUERY
  SELECT p.id, COALESCE(p.full_name, p.email) FROM profiles p
   WHERE p.id IN (SELECT created_by FROM jos_stock_movements WHERE factory_id = _factory
                  UNION SELECT requested_by FROM jos_material_requests WHERE factory_id = _factory
                  UNION SELECT decided_by FROM jos_material_requests WHERE factory_id = _factory
                  UNION SELECT created_by FROM jos_production_runs WHERE factory_id = _factory
                  UNION SELECT verified_by FROM jos_production_runs WHERE factory_id = _factory
                  UNION SELECT created_by FROM jos_sales WHERE factory_id = _factory
                  UNION SELECT received_by FROM jos_payments WHERE factory_id = _factory
                  UNION SELECT verified_by FROM jos_payments WHERE factory_id = _factory
                  UNION SELECT created_by FROM jos_expenses WHERE factory_id = _factory
                  UNION SELECT requested_by FROM jos_stock_adjustments WHERE factory_id = _factory
                  UNION SELECT closed_by FROM jos_daily_closings WHERE factory_id = _factory
                  UNION SELECT reconciled_by FROM jos_reconciliations WHERE factory_id = _factory
                  UNION SELECT created_by FROM jos_receipts WHERE factory_id = _factory);
END;
$$;
GRANT EXECUTE ON FUNCTION public.jos_user_names(uuid) TO authenticated;

-- 12. RLS: read-only, per factory and department ------------------------------
DO $$
DECLARE t record;
BEGIN
  FOR t IN SELECT * FROM (VALUES
    -- table, departments that may read (NULL = any Jos department)
    ('jos_items', NULL::text[]),
    ('jos_stock_movements', NULL),
    ('jos_receipts', ARRAY['store','accounting']),
    ('jos_material_requests', ARRAY['store','production']),
    ('jos_material_returns', ARRAY['store','production']),
    ('jos_stock_adjustments', ARRAY['store']),
    ('jos_stock_transfers', ARRAY['store']),
    ('jos_production_plans', ARRAY['production','store']),
    ('jos_production_runs', NULL),
    ('jos_customers', ARRAY['sales','accounting']),
    ('jos_sales', ARRAY['sales','accounting']),
    ('jos_payments', ARRAY['sales','accounting']),
    ('jos_dispatches', ARRAY['sales','accounting','store']),
    ('jos_sales_returns', ARRAY['sales','accounting']),
    ('jos_daily_closings', ARRAY['sales','accounting']),
    ('jos_expense_categories', ARRAY['accounting']),
    ('jos_expenses', ARRAY['accounting']),
    ('jos_cash_book', ARRAY['accounting']),
    ('jos_reconciliations', ARRAY['accounting'])
  ) v(tbl, depts) LOOP
    EXECUTE format('ALTER TABLE public.%I ENABLE ROW LEVEL SECURITY', t.tbl);
    EXECUTE format('REVOKE ALL ON public.%I FROM anon, authenticated', t.tbl);
    EXECUTE format('GRANT SELECT ON public.%I TO authenticated', t.tbl);
    EXECUTE format('GRANT ALL ON public.%I TO service_role', t.tbl);
    EXECUTE format('DROP POLICY IF EXISTS "jos read" ON public.%I', t.tbl);
    IF t.depts IS NULL THEN
      EXECUTE format('CREATE POLICY "jos read" ON public.%I FOR SELECT TO authenticated
                        USING (public.jos_can(auth.uid(), factory_id, NULL, false))', t.tbl);
    ELSE
      EXECUTE format('CREATE POLICY "jos read" ON public.%I FOR SELECT TO authenticated
                        USING (public.jos_can_any(auth.uid(), factory_id, %L::text[]))', t.tbl, t.depts);
    END IF;
  END LOOP;
END $$;

-- Line tables follow their header row.
ALTER TABLE public.jos_receipt_lines ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.jos_material_request_lines ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.jos_production_consumption ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.jos_sale_lines ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.jos_sales_return_lines ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.jos_receipt_lines, public.jos_material_request_lines, public.jos_production_consumption,
              public.jos_sale_lines, public.jos_sales_return_lines FROM anon, authenticated;
GRANT SELECT ON public.jos_receipt_lines, public.jos_material_request_lines, public.jos_production_consumption,
               public.jos_sale_lines, public.jos_sales_return_lines TO authenticated;
GRANT ALL ON public.jos_receipt_lines, public.jos_material_request_lines, public.jos_production_consumption,
             public.jos_sale_lines, public.jos_sales_return_lines TO service_role;

DROP POLICY IF EXISTS "jos read" ON public.jos_receipt_lines;
CREATE POLICY "jos read" ON public.jos_receipt_lines FOR SELECT TO authenticated
  USING (EXISTS (SELECT 1 FROM public.jos_receipts h WHERE h.id = receipt_id));
DROP POLICY IF EXISTS "jos read" ON public.jos_material_request_lines;
CREATE POLICY "jos read" ON public.jos_material_request_lines FOR SELECT TO authenticated
  USING (EXISTS (SELECT 1 FROM public.jos_material_requests h WHERE h.id = request_id));
DROP POLICY IF EXISTS "jos read" ON public.jos_production_consumption;
CREATE POLICY "jos read" ON public.jos_production_consumption FOR SELECT TO authenticated
  USING (EXISTS (SELECT 1 FROM public.jos_production_runs h WHERE h.id = run_id));
DROP POLICY IF EXISTS "jos read" ON public.jos_sale_lines;
CREATE POLICY "jos read" ON public.jos_sale_lines FOR SELECT TO authenticated
  USING (EXISTS (SELECT 1 FROM public.jos_sales h WHERE h.id = sale_id));
DROP POLICY IF EXISTS "jos read" ON public.jos_sales_return_lines;
CREATE POLICY "jos read" ON public.jos_sales_return_lines FOR SELECT TO authenticated
  USING (EXISTS (SELECT 1 FROM public.jos_sales_returns h WHERE h.id = return_id));

-- 13. Who may call the posting functions: signed-in users; each checks access.
DO $$
DECLARE f record;
BEGIN
  FOR f IN SELECT p.oid::regprocedure AS sig FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
            WHERE n.nspname = 'public' AND p.proname IN (
              'jos_save_item','jos_receive_stock','jos_request_materials','jos_decide_request','jos_issue_request',
              'jos_return_materials','jos_request_adjustment','jos_decide_adjustment','jos_transfer_out',
              'jos_save_plan','jos_cancel_plan','jos_submit_production','jos_verify_production','jos_transfer_finished',
              'jos_save_customer','jos_create_sale','jos_record_payment','jos_verify_payment','jos_reverse_payment',
              'jos_void_sale','jos_dispatch_sale','jos_sales_return','jos_close_sales_day','jos_save_expense_category',
              'jos_record_expense','jos_reverse_expense','jos_cash_entry','jos_reconcile') LOOP
    EXECUTE format('REVOKE ALL ON FUNCTION %s FROM PUBLIC, anon', f.sig);
    EXECUTE format('GRANT EXECUTE ON FUNCTION %s TO authenticated', f.sig);
  END LOOP;
END $$;

NOTIFY pgrst, 'reload schema';
