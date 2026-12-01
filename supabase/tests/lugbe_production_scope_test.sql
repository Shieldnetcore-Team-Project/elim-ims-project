-- ============================================================================
-- Acceptance test: Lugbe production batches save (20261201140000)
-- ============================================================================

INSERT INTO auth.users(id, email) VALUES ('7a000000-0000-0000-0000-000000000001', 'admin@lps');
INSERT INTO user_roles(user_id, role, factory_id) VALUES ('7a000000-0000-0000-0000-000000000001', 'super_admin', NULL)
ON CONFLICT DO NOTHING;
INSERT INTO products(id, factory_id, name, unit, unit_price, current_stock, product_type) VALUES
  ('7b000000-0000-0000-0000-000000000001', (SELECT id FROM factories WHERE code = 'lugbe'), 'LPS 75cl Bottle Water', 'Pack', 100, 0, 'finished'),
  ('7b000000-0000-0000-0000-000000000002', (SELECT id FROM factories WHERE code = 'water'), 'LPS 75cl Bottle Water', 'Pack', 100, 0, 'finished');

CREATE OR REPLACE FUNCTION pg_temp.check(p_ok boolean, p_msg text) RETURNS void LANGUAGE plpgsql AS $$
BEGIN IF p_ok IS NOT TRUE THEN RAISE EXCEPTION 'ASSERTION FAILED: %', p_msg; END IF; END;
$$;

-- @@ Test 1: a Lugbe batch saves as the WATER line; Kubwa's is unchanged
DO $$
DECLARE v jsonb;
BEGIN
  PERFORM set_config('test.uid', '7a000000-0000-0000-0000-000000000001', false);
  v := public.create_production(jsonb_build_object('factory_id', (SELECT id FROM factories WHERE code = 'lugbe'),
         'product_id', '7b000000-0000-0000-0000-000000000001', 'quantity_produced', 75, 'unit', 'Pack', 'shift', 'day'));
  PERFORM pg_temp.check((SELECT production_scope FROM production WHERE id = (v->>'id')::uuid) = 'WATER', 'lugbe batch = WATER');
  v := public.create_production(jsonb_build_object('factory_id', (SELECT id FROM factories WHERE code = 'water'),
         'product_id', '7b000000-0000-0000-0000-000000000002', 'quantity_produced', 75, 'unit', 'Pack', 'shift', 'day'));
  PERFORM pg_temp.check((SELECT production_scope FROM production WHERE id = (v->>'id')::uuid) = 'WATER', 'kubwa batch = WATER');
END $$;
