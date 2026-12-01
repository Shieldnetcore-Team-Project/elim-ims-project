-- ============================================================================
-- Lugbe: its own Company Retail Shop (outlet), so the Warehouse can post to it
-- ----------------------------------------------------------------------------
-- User (2026-12-01): in Lugbe, Warehouse -> Post -> Company Retail Shop shows
-- no Retail Shop to pick. The box lists the factory's outlet (sales_reps,
-- kind 'outlet'). Kubwa's was made by seed_retail_outlet (20261014170000,
-- Kubwa only); Lugbe's setup copy (20261121140000) didn't include one, so
-- Lugbe has none.
-- This adds Lugbe's outlet, named like Kubwa's (else "Retail Shop"), with
-- the phone from the user's customer list. Its code (OUTLET-01) is given by
-- the usual trigger. Postings, the Retail Shop's POS stock, cash-ups and the
-- outlet's account then work in Lugbe as they do in Kubwa.
-- Lugbe only: Kubwa's outlet is read for its name, nothing in Kubwa changes.
-- Does nothing if Lugbe already has an outlet. Safe to run again.
-- ============================================================================

DO $$
DECLARE
  v_lugbe uuid := (SELECT id FROM factories WHERE code = 'lugbe');
  v_name text := COALESCE(
    (SELECT r.full_name FROM sales_reps r JOIN factories f ON f.id = r.factory_id
      WHERE f.code = 'water' AND r.kind = 'outlet' AND r.status = 'active'
      ORDER BY r.created_at LIMIT 1),
    'Retail Shop');
BEGIN
  IF v_lugbe IS NULL THEN
    RAISE NOTICE 'No Lugbe Factory -- nothing changed';
    RETURN;
  END IF;
  IF EXISTS (SELECT 1 FROM sales_reps WHERE factory_id = v_lugbe AND kind = 'outlet') THEN
    RAISE NOTICE 'Lugbe already has a Retail Shop outlet (%) -- nothing changed',
      (SELECT string_agg(full_name || ' / ' || status, ', ') FROM sales_reps WHERE factory_id = v_lugbe AND kind = 'outlet');
    RETURN;
  END IF;
  INSERT INTO sales_reps (factory_id, full_name, phone, status, kind, remarks)
  VALUES (v_lugbe, v_name, '07066851602', 'active', 'outlet',
          'Company retail outlet — stocked from the Warehouse, sells to walk-in customers.');
  INSERT INTO audit_logs (user_id, factory_id, action, entity, entity_id, new_value)
  VALUES (auth.uid(), v_lugbe, 'create', 'sales_reps', 'LUGBE-RETAIL-OUTLET',
          jsonb_build_object('name', v_name, 'kind', 'outlet',
                             'reason', 'Lugbe Warehouse can post to its Retail Shop (user, 2026-12-01)'));
  RAISE NOTICE 'Lugbe Retail Shop outlet "%" added -- the Warehouse can now post to it', v_name;
END $$;
