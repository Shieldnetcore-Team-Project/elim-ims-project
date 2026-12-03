-- ============================================================================
-- Lugbe Retail Shop: balance brought forward, opening stock for 1 Dec 2026
-- ----------------------------------------------------------------------------
-- User (2026-12-03): "do a balance brought forward with these products as
-- opening balance for 1st of december in lugbe factory -- retail shop":
--   75cl Bottled Water 109 packs, 50cl Bottled Water 98 packs, Sachet 88 bags.
--
-- The shop's day figures (Retail › day / cash-up) take a day's opening from
-- its stock ledger: everything moved before that day. So for each product one
-- 'adjustment' move dated 30 Nov 23:59 (Lagos), reason "Balance brought
-- forward", tops the ledger up (or down) so it stands at the figure at the
-- start of 1 Dec. Everything the shop did on 1-3 Dec (goods in, sales,
-- returns) stays and carries on from it, and the shop's stock now (rep_stock)
-- moves by the same amount so it agrees with the ledger.
-- Lugbe only (Kubwa untouched); other products left alone. Audit-logged.
-- Safe to run again: a product already opening 1 Dec at its figure is skipped.
-- ============================================================================

DO $$
DECLARE
  v_f uuid := (SELECT id FROM factories WHERE code = 'lugbe');
  v_outlet uuid;
  v_n int;
  v_line record;
  v_p products%ROWTYPE;
  v_open numeric;
  v_delta numeric;
  v_now numeric;
  v_at constant timestamptz := '2026-11-30 23:59:00 Africa/Lagos'::timestamptz;
  v_done jsonb := '[]'::jsonb;
  v_closed text;
BEGIN
  IF v_f IS NULL THEN RAISE EXCEPTION 'Lugbe Factory not found -- nothing changed'; END IF;

  SELECT count(*), min(id::text)::uuid INTO v_n, v_outlet
    FROM sales_reps WHERE factory_id = v_f AND kind = 'outlet' AND status = 'active';
  IF v_n <> 1 THEN
    RAISE NOTICE 'SKIPPED -- Lugbe has % active retail shops (expected 1); nothing changed', v_n;
    RETURN;
  END IF;

  FOR v_line IN SELECT * FROM (VALUES ('75cl%', '75cl Bottled Water', 109::numeric),
                                      ('50cl%', '50cl Bottled Water', 98::numeric),
                                      ('sachet%', 'Sachet Water', 88::numeric)) t(pat, label, qty) LOOP
    SELECT count(*) INTO v_n FROM products
     WHERE factory_id = v_f AND active AND product_type::text = 'finished'
       AND lower(regexp_replace(name, '[^a-zA-Z0-9.]', '', 'g')) LIKE v_line.pat;
    IF v_n <> 1 THEN
      RAISE NOTICE 'SKIPPED % -- % Lugbe products match (%)', v_line.label, v_n,
        (SELECT string_agg(name, ', ') FROM products WHERE factory_id = v_f AND active
            AND product_type::text = 'finished'
            AND lower(regexp_replace(name, '[^a-zA-Z0-9.]', '', 'g')) LIKE v_line.pat);
      CONTINUE;
    END IF;
    SELECT * INTO v_p FROM products
     WHERE factory_id = v_f AND active AND product_type::text = 'finished'
       AND lower(regexp_replace(name, '[^a-zA-Z0-9.]', '', 'g')) LIKE v_line.pat;

    -- Opening on 1 Dec as the day figures see it.
    SELECT COALESCE(SUM(quantity), 0) INTO v_open FROM rep_stock_movements
     WHERE sales_rep_id = v_outlet AND product_id = v_p.id
       AND (created_at AT TIME ZONE 'Africa/Lagos')::date < DATE '2026-12-01';
    v_delta := v_line.qty - v_open;
    IF v_delta = 0 THEN
      RAISE NOTICE '% already opens 1 Dec at % -- left alone', v_p.name, v_line.qty;
      CONTINUE;
    END IF;

    SELECT quantity INTO v_now FROM rep_stock WHERE sales_rep_id = v_outlet AND product_id = v_p.id FOR UPDATE;
    IF NOT FOUND THEN
      v_now := 0;
      INSERT INTO rep_stock(sales_rep_id, product_id, factory_id, quantity) VALUES (v_outlet, v_p.id, v_f, 0);
    END IF;
    IF v_now + v_delta < 0 THEN
      RAISE NOTICE 'SKIPPED % -- shop holds % now; taking the opening to % (change %) would leave it below 0',
        v_p.name, v_now, v_line.qty, v_delta;
      CONTINUE;
    END IF;

    UPDATE rep_stock SET quantity = v_now + v_delta, updated_at = now()
     WHERE sales_rep_id = v_outlet AND product_id = v_p.id;
    INSERT INTO rep_stock_movements(factory_id, sales_rep_id, product_id, movement_type, quantity, reference, reason,
                                    user_id, quantity_before, quantity_after, created_at)
    VALUES (v_f, v_outlet, v_p.id, 'adjustment', v_delta, 'BBF-20261201',
            'Balance brought forward -- opening 1 Dec 2026', auth.uid(), v_open, v_line.qty, v_at);
    v_done := v_done || jsonb_build_object('product', v_p.name, 'opening_was', v_open, 'opening', v_line.qty,
                                           'change', v_delta, 'stock_was', v_now, 'stock_now', v_now + v_delta);
    RAISE NOTICE '%: opening 1 Dec % -> % (change %); shop stock now % -> %',
      v_p.name, v_open, v_line.qty, v_delta, v_now, v_now + v_delta;
  END LOOP;

  IF jsonb_array_length(v_done) > 0 THEN
    INSERT INTO audit_logs(user_id, factory_id, action, entity, entity_id, new_value)
    VALUES (auth.uid(), v_f, 'shop_stock_bbf', 'sales_reps', v_outlet::text,
            jsonb_build_object('reference', 'BBF-20261201', 'opening_date', '2026-12-01', 'lines', v_done));

    SELECT string_agg(r.close_date::text, ', ' ORDER BY r.close_date) INTO v_closed
      FROM outlet_day_reconciliations r
     WHERE r.sales_rep_id = v_outlet AND r.close_date >= DATE '2026-12-01';
    IF v_closed IS NOT NULL THEN
      RAISE NOTICE 'Note: the shop already has cash-ups saved for % -- their saved stock figures were taken before this balance', v_closed;
    END IF;
  END IF;
END $$;
