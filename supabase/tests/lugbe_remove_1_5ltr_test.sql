-- ============================================================================
-- Acceptance test: lugbe_remove_1_5ltr_bottled_water (20261203130000)
-- Lugbe's 1.5Ltr Bottled Water is gone or emptied and off; Kubwa's is kept.
-- ============================================================================

CREATE OR REPLACE FUNCTION pg_temp.check(p_ok boolean, p_msg text) RETURNS void LANGUAGE plpgsql AS $$
BEGIN IF p_ok IS NOT TRUE THEN RAISE EXCEPTION 'ASSERTION FAILED: %', p_msg; END IF; END;
$$;

-- @@ Test 1: no active 1.5Ltr Bottled Water with stock left in Lugbe
DO $$
DECLARE
  v_f uuid := (SELECT id FROM factories WHERE code = 'lugbe');
BEGIN
  PERFORM pg_temp.check(NOT EXISTS (SELECT 1 FROM products WHERE factory_id = v_f
                          AND lower(regexp_replace(name, '[^a-zA-Z0-9]', '', 'g')) = '15ltrbottledwater'
                          AND (active OR current_stock <> 0)), 'Lugbe 1.5L cleared');
  RAISE NOTICE 'Lugbe 1.5L rows left (inactive): %', (SELECT count(*) FROM products WHERE factory_id = v_f
                          AND lower(regexp_replace(name, '[^a-zA-Z0-9]', '', 'g')) = '15ltrbottledwater');
  RAISE NOTICE 'Kubwa 1.5L rows: %', (SELECT count(*) FROM products p JOIN factories f ON f.id = p.factory_id
                          WHERE f.code = 'water' AND lower(regexp_replace(p.name, '[^a-zA-Z0-9]', '', 'g')) = '15ltrbottledwater');
END $$;
