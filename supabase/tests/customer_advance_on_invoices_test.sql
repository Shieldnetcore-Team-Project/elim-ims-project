-- ============================================================================
-- Acceptance tests: 20261210110000_customer_advance_on_invoices.sql
-- A Lugbe distributor pays 4,575,000 ahead; a 2,025,000 supply is taken from
-- the advance; the invoice and the Accountant read the 2,550,000 left.
-- ============================================================================

INSERT INTO auth.users(id, email) VALUES ('ae200000-0000-0000-0000-000000000001', 'admin@adv');
INSERT INTO user_roles(user_id, role, factory_id) VALUES
  ('ae200000-0000-0000-0000-000000000001', 'super_admin', NULL)
ON CONFLICT DO NOTHING;
INSERT INTO products(id, factory_id, name, unit, unit_price, current_stock, product_type)
SELECT 'de200000-0000-0000-0000-000000000001', id, 'ADV 35cl', 'Pack', 2450, 1000, 'finished'
  FROM factories WHERE code = 'lugbe';
INSERT INTO customers(id, factory_id, name, registered)
SELECT 'ce200000-0000-0000-0000-000000000001', id, 'ADV Distributor', true
  FROM factories WHERE code = 'lugbe';
SELECT set_config('test.uid', 'ae200000-0000-0000-0000-000000000001', false);

CREATE OR REPLACE FUNCTION pg_temp.check(p_ok boolean, p_msg text) RETURNS void LANGUAGE plpgsql AS $$
BEGIN IF p_ok IS NOT TRUE THEN RAISE EXCEPTION 'ASSERTION FAILED: %', p_msg; END IF; END;
$$;

-- @@ Test 1: paid ahead, supplied after -- taken from the advance, shown everywhere
DO $$
DECLARE
  f uuid := (SELECT id FROM factories WHERE code = 'lugbe');
  c uuid := 'ce200000-0000-0000-0000-000000000001';
  v jsonb; m jsonb; p jsonb;
BEGIN
  PERFORM public.record_payment(jsonb_build_object('factory_id', f, 'customer_id', c, 'amount', 4575000,
            'payment_method', 'pos', 'idempotency_key', 'adv-test-1'));
  PERFORM pg_temp.check((SELECT credit_balance FROM customers WHERE id = c) = 4575000, 'advance held');

  v := public.create_sale(jsonb_build_object('factory_id', f, 'customer_id', c, 'customer_name', 'ADV Distributor',
         'items', jsonb_build_array(jsonb_build_object('product_id', 'de200000-0000-0000-0000-000000000001',
                                                       'quantity', 500, 'unit_price', 2450))));
  PERFORM pg_temp.check((SELECT credit_applied FROM sales WHERE id = (v->>'sale_id')::uuid) = 1225000
                        AND (SELECT balance FROM sales WHERE id = (v->>'sale_id')::uuid) = 0, 'paid from advance: ' || v::text);

  m := public.customer_money(c);
  PERFORM pg_temp.check((m->>'advance')::numeric = 3350000 AND (m->>'owed')::numeric = 0, 'customer_money: ' || m::text);
  p := public.sale_invoice_party((v->>'sale_id')::uuid);
  PERFORM pg_temp.check((p->'customer'->>'credit_balance')::numeric = 3350000, 'on the invoice: ' || p::text);
END $$;
