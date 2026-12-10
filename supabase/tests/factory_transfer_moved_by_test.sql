-- ============================================================================
-- Acceptance tests: 20261210130000_factory_transfer_moved_by_marketer.sql
-- Kubwa -> Lugbe posting names the marketer moving the goods; both sides see it.
-- ============================================================================

INSERT INTO auth.users(id, email) VALUES ('ae300000-0000-0000-0000-000000000001', 'admin@ftm');
INSERT INTO user_roles(user_id, role, factory_id) VALUES
  ('ae300000-0000-0000-0000-000000000001', 'super_admin', NULL)
ON CONFLICT DO NOTHING;
INSERT INTO products(id, factory_id, name, unit, unit_price, current_stock, product_type)
SELECT 'de300000-0000-0000-0000-000000000001', id, 'FTM 50cl', 'Pack', 2550, 100, 'finished' FROM factories WHERE code = 'water';
INSERT INTO products(id, factory_id, name, unit, unit_price, current_stock, product_type)
SELECT 'de300000-0000-0000-0000-000000000002', id, 'FTM 50cl', 'Pack', 2550, 0, 'finished' FROM factories WHERE code = 'lugbe';
INSERT INTO sales_reps(id, factory_id, full_name, status, kind)
SELECT 'c3300000-0000-0000-0000-000000000001', id, 'FTM Lugbe Marketer', 'active', 'rep' FROM factories WHERE code = 'lugbe';
INSERT INTO sales_reps(id, factory_id, full_name, status, kind)
SELECT 'c3300000-0000-0000-0000-000000000002', id, 'FTM Gone Marketer', 'inactive', 'rep' FROM factories WHERE code = 'water';
SELECT set_config('test.uid', 'ae300000-0000-0000-0000-000000000001', false);

CREATE OR REPLACE FUNCTION pg_temp.check(p_ok boolean, p_msg text) RETURNS void LANGUAGE plpgsql AS $$
BEGIN IF p_ok IS NOT TRUE THEN RAISE EXCEPTION 'ASSERTION FAILED: %', p_msg; END IF; END;
$$;

-- @@ Test 1: the marketer is listed, saved and shown on both sides
DO $$
DECLARE
  k uuid := (SELECT id FROM factories WHERE code = 'water');
  l uuid := (SELECT id FROM factories WHERE code = 'lugbe');
  r jsonb; e text;
BEGIN
  PERFORM pg_temp.check(EXISTS (SELECT 1 FROM public.factory_transfer_movers(k)
                                 WHERE id = 'c3300000-0000-0000-0000-000000000001' AND factory = 'Lugbe'), 'other factory''s marketer listed');
  PERFORM pg_temp.check(NOT EXISTS (SELECT 1 FROM public.factory_transfer_movers(k)
                                     WHERE id = 'c3300000-0000-0000-0000-000000000002'), 'inactive not listed');

  BEGIN
    PERFORM public.post_factory_transfer(jsonb_build_object('factory_id', k, 'to_factory_id', l,
      'moved_by_rep_id', 'c3300000-0000-0000-0000-000000000002',
      'items', jsonb_build_array(jsonb_build_object('product_id', 'de300000-0000-0000-0000-000000000001', 'quantity', 5))));
  EXCEPTION WHEN OTHERS THEN e := SQLERRM; END;
  PERFORM pg_temp.check(e LIKE '%active marketer%', 'inactive refused: ' || COALESCE(e, 'none'));

  r := public.post_factory_transfer(jsonb_build_object('factory_id', k, 'to_factory_id', l,
         'moved_by_rep_id', 'c3300000-0000-0000-0000-000000000001',
         'items', jsonb_build_array(jsonb_build_object('product_id', 'de300000-0000-0000-0000-000000000001', 'quantity', 10))));
  PERFORM pg_temp.check((SELECT current_stock FROM products WHERE id = 'de300000-0000-0000-0000-000000000002') = 10, 'Lugbe +10');
  PERFORM pg_temp.check((SELECT moved_by FROM public.factory_transfers_list(k, CURRENT_DATE - 1, CURRENT_DATE + 1)
                          WHERE direction = 'out') = 'FTM Lugbe Marketer', 'Kubwa sees mover');
  PERFORM pg_temp.check((SELECT moved_by FROM public.factory_transfers_list(l, CURRENT_DATE - 1, CURRENT_DATE + 1)
                          WHERE direction = 'in') = 'FTM Lugbe Marketer', 'Lugbe sees mover');

  -- Without one, as before.
  r := public.post_factory_transfer(jsonb_build_object('factory_id', k, 'to_factory_id', l,
         'items', jsonb_build_array(jsonb_build_object('product_id', 'de300000-0000-0000-0000-000000000001', 'quantity', 1))));
  PERFORM pg_temp.check((SELECT moved_by_rep_id FROM factory_transfers WHERE transfer_number = r->>'transfer_number') IS NULL, 'optional');
END $$;
