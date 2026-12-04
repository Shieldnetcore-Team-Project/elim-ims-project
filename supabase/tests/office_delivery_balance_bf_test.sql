-- ============================================================================
-- Acceptance tests: office_delivery_balance_bf
-- (20261204100000_office_delivery_balance_bf.sql)
--
-- The migration already ran against Lugbe's customer list (20261201170000).
-- All 17 sheet names are found there (I.C World = "I. C WORLD EMPHORIA").
-- Kubwa is untouched.
-- ============================================================================

CREATE OR REPLACE FUNCTION pg_temp.check(p_ok boolean, p_msg text) RETURNS void LANGUAGE plpgsql AS $$
BEGIN IF p_ok IS NOT TRUE THEN RAISE EXCEPTION 'ASSERTION FAILED: %', p_msg; END IF; END;
$$;

-- @@ Test 1: balances on the Lugbe customers, dated, on the ledger; Kubwa untouched
DO $$
DECLARE
  v_l uuid := (SELECT id FROM factories WHERE code = 'lugbe');
  v_k uuid := (SELECT id FROM factories WHERE code = 'water');
  v_id uuid;
BEGIN
  PERFORM pg_temp.check((SELECT count(*) FROM debts WHERE factory_id = v_l AND sale_id IS NULL
                          AND customer_id IN (SELECT customer_id FROM customer_account_transactions
                                               WHERE idempotency_key LIKE 'bbf-office-%')) = 17, 'seventeen balances');
  PERFORM pg_temp.check((SELECT sum(total_amount) FROM debts d WHERE d.factory_id = v_l AND d.sale_id IS NULL
                          AND EXISTS (SELECT 1 FROM customer_account_transactions t
                                       WHERE t.customer_id = d.customer_id AND t.idempotency_key LIKE 'bbf-office-%'))
                        = 32947414, 'total 32,947,414');
  PERFORM pg_temp.check((SELECT outstanding_balance FROM customers WHERE factory_id = v_l AND name = 'Welfare Dept. Dunamis') = 108800, 'welfare alias');
  PERFORM pg_temp.check((SELECT outstanding_balance FROM customers WHERE factory_id = v_l AND name = 'PRINCE EBEANO LOKO') = 3943150, 'ebeano loko alias');
  SELECT id INTO v_id FROM customers WHERE factory_id = v_l AND name = 'Dunamis Convention';
  PERFORM pg_temp.check((SELECT outstanding_balance FROM customers WHERE id = v_id) = 12134000, 'convention owes');
  PERFORM pg_temp.check((SELECT (created_at AT TIME ZONE 'Africa/Lagos')::date FROM debts WHERE customer_id = v_id) = '2026-11-28', 'dated 28 Nov');
  PERFORM pg_temp.check(NOT EXISTS (SELECT 1 FROM customer_account_transactions t JOIN customers c ON c.id = t.customer_id
                                     WHERE c.factory_id = v_k AND t.idempotency_key LIKE 'bbf-office-%'), 'Kubwa untouched');
END $$;

-- @@ Test 2: all names found; distributor accounts show it in Lugbe only; rerun adds nothing
DO $$
DECLARE
  v_l uuid := (SELECT id FROM factories WHERE code = 'lugbe');
  v_k uuid := (SELECT id FROM factories WHERE code = 'water');
  v_id uuid;
  r jsonb;
BEGIN
  r := public._lugbe_office_delivery_bbf_20261204();
  PERFORM pg_temp.check((r->>'balances')::int = 0, 'rerun adds nothing: ' || r::text);
  PERFORM pg_temp.check(jsonb_array_length(r->'not_loaded') = 0, 'all found: ' || r::text);
  PERFORM pg_temp.check((SELECT outstanding_balance FROM customers WHERE factory_id = v_l AND name = 'I. C WORLD EMPHORIA') = 1060000, 'I.C World');

  INSERT INTO auth.users(id, email) VALUES ('a4100000-0000-0000-0000-000000000001', 'admin@odbf');
  INSERT INTO user_roles(user_id, role) VALUES ('a4100000-0000-0000-0000-000000000001', 'super_admin') ON CONFLICT DO NOTHING;
  PERFORM set_config('test.uid', 'a4100000-0000-0000-0000-000000000001', true);
  SELECT id INTO v_id FROM customers WHERE factory_id = v_l AND name = 'Dunamis Convention';
  PERFORM pg_temp.check((SELECT outstanding FROM public.distributor_accounts(v_l) WHERE customer_id = v_id) = 12134000,
                        'Lugbe distributor account shows the balance');

  -- Kubwa: a sale-less debt is not added to the distributor figures.
  INSERT INTO customers(factory_id, name, registered) VALUES (v_k, 'BF Test Kubwa', true) RETURNING id INTO v_id;
  INSERT INTO debts(factory_id, customer_id, total_amount, outstanding) VALUES (v_k, v_id, 500, 500);
  PERFORM pg_temp.check((SELECT outstanding FROM public.distributor_accounts(v_k) WHERE customer_id = v_id) = 0,
                        'Kubwa figures unchanged');
END $$;
