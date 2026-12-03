-- Acceptance test: 20261203150000_finance_reads_maintenance -- Accounts may read the maintenance log tables.
CREATE OR REPLACE FUNCTION pg_temp.check(p_ok boolean, p_msg text) RETURNS void LANGUAGE plpgsql AS $$
BEGIN IF p_ok IS NOT TRUE THEN RAISE EXCEPTION 'ASSERTION FAILED: %', p_msg; END IF; END;
$$;

-- @@ Test 1: read policies for Accounts exist on every maintenance log table
DO $$
BEGIN
  PERFORM pg_temp.check((SELECT count(*) FROM pg_policies WHERE policyname LIKE 'accounts read maintenance %') = 5,
                        'five Accounts read policies');
END $$;
