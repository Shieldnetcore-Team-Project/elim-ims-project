-- ============================================================================
-- Maintenance › Parts Inventory: the "Monthly report for spare parts store"
-- ----------------------------------------------------------------------------
-- User (2026-12-06), with the factory's "MONTHLY REPORT FOR SPARE PARTS
-- STORE NOVEMBER 2026" (S/N, Description, Opening stock, New stock, Total
-- stock, Qty out, Received by, Closing stock): "add all these items and the
-- qty as bbf to be an opening stocks in the parts inventory in Maintenance
-- page", then "in the parts inventory, lets have these filed below and make
-- sure all the figures tally and filled into the fields".
--
-- 1. maintenance_parts_sheet(factory, from, to): one row per part for the
--    period -- Opening, New stock (received / bought / returned / count up),
--    Total, Qty out (issued / count down), Received by (who the issues went
--    to), Closing -- worked out from the parts ledger by movement date, so
--    Opening + New = Total and Total - Out = Closing always hold, and
--    Closing is the part's stock at the end of the period. A day's Opening
--    is the day before's Closing. With the part number (S/N), in S/N order.
-- 2. import_maintenance_parts_sheet(factory, month, rows): loads the paper
--    sheet. Every row must tally (Opening + New = Total, Total - Out =
--    Closing) or nothing is loaded. For each row: the part is found by name
--    (case / spaces / punctuation ignored) or added; Opening goes in on the
--    1st of the month ('opening'), New stock on the last day ('received'),
--    Qty out on the last day ('issued', to the Received by name); stock on
--    hand = Closing. A part that already has ledger lines is left alone and
--    reported (never counted twice). Returns a line per row.
-- Audit-logged. Safe to run again.
-- ============================================================================

DROP FUNCTION IF EXISTS public.maintenance_parts_sheet(uuid, date, date);
CREATE OR REPLACE FUNCTION public.maintenance_parts_sheet(p_factory uuid, p_from date, p_to date)
RETURNS TABLE(part_id uuid, part_number text, name text, unit text, category text, is_active boolean, opening numeric, new_stock numeric,
              total_stock numeric, qty_out numeric, received_by text, closing numeric)
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public AS $$
BEGIN
  IF NOT (public.has_permission(auth.uid(), 'logistics'::module_key, 'read'::action_key)
          OR public.is_requisition_accounts(auth.uid())) THEN
    RAISE EXCEPTION 'Insufficient permissions';
  END IF;
  RETURN QUERY
  WITH mv AS (
    SELECT m.part_id, m.movement_type, m.quantity, m.movement_date, m.source
      FROM maintenance_stock_movements m WHERE m.factory_id = p_factory
  ), agg AS (
    SELECT p.id,
           -- stock at the end of the period
           p.quantity_on_hand - COALESCE((SELECT SUM(x.quantity) FROM mv x
                                           WHERE x.part_id = p.id AND x.movement_date > p_to), 0) AS close_q,
           COALESCE((SELECT SUM(x.quantity) FROM mv x
                      WHERE x.part_id = p.id AND x.movement_date BETWEEN p_from AND p_to
                        AND x.movement_type = 'opening'), 0) AS open_in,
           COALESCE((SELECT SUM(x.quantity) FROM mv x
                      WHERE x.part_id = p.id AND x.movement_date BETWEEN p_from AND p_to
                        AND x.movement_type <> 'opening' AND x.quantity > 0), 0) AS new_q,
           COALESCE((SELECT -SUM(x.quantity) FROM mv x
                      WHERE x.part_id = p.id AND x.movement_date BETWEEN p_from AND p_to
                        AND x.movement_type <> 'opening' AND x.quantity < 0), 0) AS out_q,
           (SELECT string_agg(DISTINCT x.source, ', ') FROM mv x
             WHERE x.part_id = p.id AND x.movement_date BETWEEN p_from AND p_to
               AND x.quantity < 0 AND x.source IS NOT NULL) AS who
      FROM maintenance_parts p
     WHERE p.factory_id = p_factory
  )
  SELECT p.id, p.part_number, p.name, p.unit, p.category, p.is_active,
         a.close_q - a.new_q + a.out_q,
         a.new_q,
         a.close_q + a.out_q,
         a.out_q,
         a.who,
         a.close_q
    FROM agg a JOIN maintenance_parts p ON p.id = a.id
   ORDER BY NULLIF(regexp_replace(COALESCE(p.part_number, ''), '[^0-9]', '', 'g'), '')::int NULLS LAST, lower(p.name);
END;
$$;
REVOKE ALL ON FUNCTION public.maintenance_parts_sheet(uuid, date, date) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.maintenance_parts_sheet(uuid, date, date) TO authenticated;

-- rows: [{ description, opening, new_stock, total_stock, qty_out, received_by, closing }]
CREATE OR REPLACE FUNCTION public.import_maintenance_parts_sheet(p_factory uuid, p_month date, p_rows jsonb)
RETURNS TABLE(line int, description text, result text)
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE
  v_uid uuid := auth.uid();
  v_from date := date_trunc('month', p_month)::date;
  v_to date := (date_trunc('month', p_month) + interval '1 month - 1 day')::date;
  v_name text := (SELECT COALESCE(NULLIF(full_name, ''), email) FROM profiles WHERE id = auth.uid());
  r record;
  v_desc text;
  v_open numeric; v_new numeric; v_total numeric; v_out numeric; v_close numeric; v_who text;
  v_part uuid;
  v_n int;
  v_bad text := '';
  v_loaded int := 0; v_skipped int := 0;
BEGIN
  IF NOT public.has_permission(v_uid, 'logistics'::module_key, 'create'::action_key) THEN
    RAISE EXCEPTION 'Insufficient permissions';
  END IF;
  IF p_factory IS NULL OR jsonb_typeof(p_rows) <> 'array' OR jsonb_array_length(p_rows) = 0 THEN
    RAISE EXCEPTION 'Nothing to load';
  END IF;

  -- Every row must tally before anything goes in.
  FOR r IN SELECT e.value AS j, e.ordinality::int AS i FROM jsonb_array_elements(p_rows) WITH ORDINALITY e LOOP
    v_desc := NULLIF(btrim(COALESCE(r.j->>'description', '')), '');
    v_open := COALESCE(NULLIF(r.j->>'opening', '')::numeric, 0);
    v_new := COALESCE(NULLIF(r.j->>'new_stock', '')::numeric, 0);
    v_total := COALESCE(NULLIF(r.j->>'total_stock', '')::numeric, v_open + v_new);
    v_out := COALESCE(NULLIF(r.j->>'qty_out', '')::numeric, 0);
    v_close := COALESCE(NULLIF(r.j->>'closing', '')::numeric, v_total - v_out);
    IF v_desc IS NULL THEN v_bad := v_bad || format('; line %s has no description', r.i);
    ELSIF v_open < 0 OR v_new < 0 OR v_out < 0 OR v_close < 0 THEN
      v_bad := v_bad || format('; line %s %s has a figure below 0', r.i, v_desc);
    ELSIF v_open + v_new <> v_total THEN
      v_bad := v_bad || format('; line %s %s: opening %s + new %s is not total %s', r.i, v_desc,
                               trim_scale(v_open), trim_scale(v_new), trim_scale(v_total));
    ELSIF v_total - v_out <> v_close THEN
      v_bad := v_bad || format('; line %s %s: total %s - out %s is not closing %s', r.i, v_desc,
                               trim_scale(v_total), trim_scale(v_out), trim_scale(v_close));
    END IF;
  END LOOP;
  IF v_bad <> '' THEN
    RAISE EXCEPTION 'Nothing loaded -- these rows do not tally: %', substr(v_bad, 3);
  END IF;

  FOR r IN SELECT e.value AS j, e.ordinality::int AS i FROM jsonb_array_elements(p_rows) WITH ORDINALITY e LOOP
    v_desc := upper(regexp_replace(btrim(r.j->>'description'), '\s+', ' ', 'g'));
    v_open := COALESCE(NULLIF(r.j->>'opening', '')::numeric, 0);
    v_new := COALESCE(NULLIF(r.j->>'new_stock', '')::numeric, 0);
    v_out := COALESCE(NULLIF(r.j->>'qty_out', '')::numeric, 0);
    v_close := v_open + v_new - v_out;
    v_who := NULLIF(upper(btrim(COALESCE(r.j->>'received_by', ''))), '');

    SELECT count(*), min(p.id::text)::uuid INTO v_n, v_part FROM maintenance_parts p
     WHERE p.factory_id = p_factory
       AND lower(regexp_replace(p.name, '[^a-zA-Z0-9]', '', 'g')) = lower(regexp_replace(v_desc, '[^a-zA-Z0-9]', '', 'g'));
    IF v_n > 1 THEN
      line := r.i; description := v_desc; result := 'NOT loaded: ' || v_n || ' parts have this name';
      v_skipped := v_skipped + 1; RETURN NEXT; CONTINUE;
    END IF;
    IF v_part IS NOT NULL AND EXISTS (SELECT 1 FROM maintenance_stock_movements WHERE part_id = v_part) THEN
      line := r.i; description := v_desc;
      result := 'NOT loaded: already in Parts Inventory with stock '
                || trim_scale((SELECT quantity_on_hand FROM maintenance_parts WHERE id = v_part));
      v_skipped := v_skipped + 1; RETURN NEXT; CONTINUE;
    END IF;
    IF v_part IS NULL THEN
      INSERT INTO maintenance_parts(factory_id, name, category, unit, created_by)
      VALUES (p_factory, v_desc, 'other', 'pcs', v_uid)
      RETURNING id INTO v_part;
    END IF;

    IF v_open > 0 THEN
      PERFORM public._maintenance_move(v_part, 'opening', v_open, NULL, v_from, NULL,
                                       'SHEET-' || to_char(v_from, 'YYYY-MM'), 'Opening stock from the spare parts sheet',
                                       NULL, NULL, NULL);
    END IF;
    IF v_new > 0 THEN
      PERFORM public._maintenance_move(v_part, 'received', v_new, NULL, v_to, NULL,
                                       'SHEET-' || to_char(v_from, 'YYYY-MM'), 'New stock from the spare parts sheet',
                                       NULL, NULL, NULL);
    END IF;
    IF v_out > 0 THEN
      PERFORM public._maintenance_move(v_part, 'issued', -v_out, NULL, v_to, v_who,
                                       'SHEET-' || to_char(v_from, 'YYYY-MM'), 'Qty out from the spare parts sheet',
                                       NULL, NULL, NULL);
    END IF;
    line := r.i; description := v_desc;
    result := format('loaded: opening %s, new %s, out %s%s, closing %s', trim_scale(v_open), trim_scale(v_new),
                     trim_scale(v_out), COALESCE(' to ' || v_who, ''), trim_scale(v_close));
    v_loaded := v_loaded + 1;
    RETURN NEXT;
  END LOOP;

  INSERT INTO audit_logs(user_id, factory_id, action, entity, entity_id, new_value)
  VALUES (v_uid, p_factory, 'import_maintenance_parts_sheet', 'maintenance_parts', to_char(v_from, 'YYYY-MM'),
          jsonb_build_object('month', to_char(v_from, 'YYYY-MM'), 'rows', jsonb_array_length(p_rows),
                             'loaded', v_loaded, 'skipped', v_skipped, 'by', v_name));
END;
$$;
REVOKE ALL ON FUNCTION public.import_maintenance_parts_sheet(uuid, date, jsonb) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.import_maintenance_parts_sheet(uuid, date, jsonb) TO authenticated;

NOTIFY pgrst, 'reload schema';
