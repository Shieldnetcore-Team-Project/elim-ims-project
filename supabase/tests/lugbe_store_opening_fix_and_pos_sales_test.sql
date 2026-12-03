-- ============================================================================
-- Acceptance tests: lugbe_store_opening_fix_and_pos_sales
-- (20261203110000_lugbe_store_opening_fix_and_pos_sales.sql)
--
-- The migration already ran against the materials 20261201110000 opened.
-- The four materials carry the new opening figures and units, with no
-- adjustments left; receipts became opening rows; retail_pos_sales returns
-- the shop's sales only.
-- ============================================================================

CREATE OR REPLACE FUNCTION pg_temp.check(p_ok boolean, p_msg text) RETURNS void LANGUAGE plpgsql AS $$
BEGIN IF p_ok IS NOT TRUE THEN RAISE EXCEPTION 'ASSERTION FAILED: %', p_msg; END IF; END;
$$;

-- @@ Test 1: the four Lugbe materials carry the new opening stock and units
DO $$
DECLARE
  v_f uuid := (SELECT id FROM factories WHERE code = 'lugbe');
  x record;
  m raw_materials%ROWTYPE;
BEGIN
  FOR x IN SELECT * FROM (VALUES ('AUTOMATIC LABEL-50CL', 45::numeric, 'Roll'),
                                 ('JUG TAMPER PROOF', 17200, 'Piece'),
                                 ('JUG PREFORM', 416, 'Piece'),
                                 ('PREFORM 14.8GM [SENTRIC 30MM]', 13, 'Bag')) AS t(n, q, u)
  LOOP
    SELECT * INTO m FROM raw_materials WHERE factory_id = v_f AND name = x.n;
    PERFORM pg_temp.check(m.current_stock = x.q, x.n || ' stock ' || m.current_stock);
    PERFORM pg_temp.check(m.opening_stock = x.q, x.n || ' opening ' || m.opening_stock);
    PERFORM pg_temp.check(m.unit = x.u, x.n || ' unit ' || m.unit);
    PERFORM pg_temp.check((SELECT sum(quantity) FROM raw_material_movements
                            WHERE material_id = m.id AND movement_type = 'opening_balance') = x.q, x.n || ' ledger');
    PERFORM pg_temp.check(NOT EXISTS (SELECT 1 FROM raw_material_movements
                            WHERE material_id = m.id AND movement_type IN ('adjusted', 'correction')), x.n || ' no adjustments');
  END LOOP;
END $$;

-- @@ Test 2: retail_pos_sales lists the outlet's sales, not the Warehouse's
DO $$
DECLARE
  v_f uuid := (SELECT id FROM factories WHERE code = 'water');
  v_outlet uuid := (SELECT id FROM sales_reps WHERE factory_id = v_f AND kind = 'outlet' LIMIT 1);
  v_admin uuid := 'ee000000-0000-0000-0000-0000000000a1';
  r jsonb;
BEGIN
  INSERT INTO auth.users(id, email) VALUES (v_admin, 'admin@pos'), ('ee000000-0000-0000-0000-0000000000a2', 'none@pos');
  INSERT INTO user_roles(user_id, role, factory_id) VALUES (v_admin, 'super_admin', v_f);
  PERFORM pg_temp.check(v_outlet IS NOT NULL, 'Kubwa has an outlet');
  INSERT INTO sales (factory_id, invoice_number, customer_name, grand_total, amount_paid, balance, sales_rep_id)
  VALUES (v_f, 'TEST-POS-1', 'Walk-in', 100, 100, 0, v_outlet),
         (v_f, 'TEST-WH-1', 'Walk-in', 200, 200, 0, NULL);
  PERFORM set_config('test.uid', v_admin::text, true);
  r := public.retail_pos_sales(v_f);
  PERFORM pg_temp.check(r @> '[{"invoice_number":"TEST-POS-1"}]'::jsonb, 'outlet sale listed');
  PERFORM pg_temp.check(NOT r @> '[{"invoice_number":"TEST-WH-1"}]'::jsonb, 'warehouse sale not listed');
  -- An account with no rights is refused.
  PERFORM set_config('test.uid', 'ee000000-0000-0000-0000-0000000000a2', true);
  BEGIN
    PERFORM public.retail_pos_sales(v_f);
    RAISE EXCEPTION 'ASSERTION FAILED: no-rights account was let in';
  EXCEPTION WHEN OTHERS THEN
    PERFORM pg_temp.check(SQLERRM = 'Insufficient permissions', SQLERRM);
  END;
END $$;

-- @@ Test 3: the Store edits a material's name and unit; no rights, no save
DO $$
DECLARE
  v_f uuid := (SELECT id FROM factories WHERE code = 'lugbe');
  v_mat uuid := (SELECT id FROM raw_materials WHERE factory_id = v_f AND name = 'MANCAP LOGO');
  v_store uuid := 'ee000000-0000-0000-0000-0000000000b1';
  v_stock numeric := (SELECT current_stock FROM raw_materials WHERE id = v_mat);
BEGIN
  INSERT INTO auth.users(id, email) VALUES (v_store, 'store@edit'), ('ee000000-0000-0000-0000-0000000000b2', 'none@edit');
  INSERT INTO user_roles(user_id, role, factory_id) VALUES (v_store, 'store_keeper', v_f);
  PERFORM set_config('test.uid', v_store::text, true);
  PERFORM public.update_raw_material(v_mat, '{"name":"Mancap Logo Sticker","unit":"Roll","remarks":"x"}'::jsonb);
  PERFORM pg_temp.check((SELECT name FROM raw_materials WHERE id = v_mat) = 'Mancap Logo Sticker', 'renamed');
  PERFORM pg_temp.check((SELECT unit FROM raw_materials WHERE id = v_mat) = 'Roll', 'unit changed');
  PERFORM pg_temp.check((SELECT current_stock FROM raw_materials WHERE id = v_mat) = v_stock, 'stock untouched');
  PERFORM set_config('test.uid', 'ee000000-0000-0000-0000-0000000000b2', true);
  BEGIN
    PERFORM public.update_raw_material(v_mat, '{"name":"Nope","unit":"Piece"}'::jsonb);
    RAISE EXCEPTION 'ASSERTION FAILED: no-rights account saved';
  EXCEPTION WHEN OTHERS THEN
    PERFORM pg_temp.check(SQLERRM = 'Insufficient permissions', SQLERRM);
  END;
END $$;
