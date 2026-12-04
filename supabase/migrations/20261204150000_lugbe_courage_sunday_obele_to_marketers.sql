-- ============================================================================
-- Lugbe: Courage Omohan and Sunday Obele move from Distributor to Marketer
-- ----------------------------------------------------------------------------
-- User (2026-12-04): "please migrate Courage & Obele Sunday from Distributor
-- to Marketer in lugbe factory".
-- Both came in with Lugbe's customer list (20261201170000) as Distributor/
-- Office Delivery customers only. For each:
--   * Marketer: a Lugbe marketer (sales_reps, kind 'rep', active) with the
--     same phone and address -- the Marketers page and Post to Marketer. A
--     Lugbe marketer already carrying the name is used (made active) instead
--     of adding a second one;
--   * Distributor: taken off the Distributor/Office Delivery lists and
--     pickers the way remove_customer does it (removed_at set, registered
--     cleared). The record itself stays, so any invoice, receipt or
--     statement that points at it still prints; Restore brings it back.
--     Refused for that person -- the distributor is kept and a notice says
--     why -- while they owe money, hold an advance, have a sale waiting for
--     approval or hold containers: settle that first, then run this again.
-- Matched in Lugbe only: a registered, not removed customer whose name has
-- "Courage" / "Obele"; nothing changes for a name that matches no or several
-- customers (a notice lists them). Kubwa's marketers (its own "Courage" and
-- "Sunday") and customers are not read or written. Audit-logged. Safe to run
-- again.
-- ============================================================================

DO $$
DECLARE
  v_f uuid := (SELECT id FROM factories WHERE code = 'lugbe');
  v_has_addr boolean := EXISTS (SELECT 1 FROM information_schema.columns
                                 WHERE table_schema = 'public' AND table_name = 'sales_reps' AND column_name = 'address');
  v_p record;
  v_n int;
  v_c customers%ROWTYPE;
  v_rep uuid;
  v_new boolean;
  v_why text;
  v_containers numeric;
BEGIN
  IF v_f IS NULL THEN
    RAISE NOTICE 'Skipped: no Lugbe factory';
    RETURN;
  END IF;

  FOR v_p IN SELECT * FROM (VALUES ('Courage', '\mcourage\M'), ('Sunday Obele', '\mobele\M')) AS t(label, pattern) LOOP
    v_n := (SELECT count(*) FROM customers
             WHERE factory_id = v_f AND registered AND removed_at IS NULL AND name ~* v_p.pattern);
    IF v_n <> 1 THEN
      -- Already moved on an earlier run?
      IF v_n = 0 AND EXISTS (SELECT 1 FROM sales_reps WHERE factory_id = v_f AND kind = 'rep' AND full_name ~* v_p.pattern) THEN
        RAISE NOTICE '%: already a Lugbe marketer, no distributor left -- nothing to do', v_p.label;
      ELSE
        RAISE NOTICE 'Skipped %: % Lugbe distributors match (%) -- nothing changed', v_p.label, v_n,
          COALESCE((SELECT string_agg(name, '; ') FROM customers
                     WHERE factory_id = v_f AND registered AND removed_at IS NULL AND name ~* v_p.pattern), 'none');
      END IF;
      CONTINUE;
    END IF;

    SELECT * INTO v_c FROM customers
     WHERE factory_id = v_f AND registered AND removed_at IS NULL AND name ~* v_p.pattern FOR UPDATE;

    -- 1. The marketer.
    v_rep := (SELECT id FROM sales_reps
               WHERE factory_id = v_f AND kind = 'rep'
                 AND lower(regexp_replace(full_name, '[^a-zA-Z0-9]', '', 'g'))
                     = lower(regexp_replace(v_c.name, '[^a-zA-Z0-9]', '', 'g'))
               ORDER BY created_at LIMIT 1);
    v_new := v_rep IS NULL;
    IF v_new THEN
      v_rep := gen_random_uuid();
      INSERT INTO sales_reps (id, factory_id, full_name, phone, status, kind)
      VALUES (v_rep, v_f, btrim(v_c.name), NULLIF(btrim(v_c.phone), ''), 'active', 'rep');
    ELSE
      UPDATE sales_reps
         SET status = 'active', phone = COALESCE(NULLIF(btrim(phone), ''), NULLIF(btrim(v_c.phone), '')),
             updated_at = now()
       WHERE id = v_rep;
    END IF;
    IF v_has_addr AND NULLIF(btrim(v_c.address), '') IS NOT NULL THEN
      EXECUTE 'UPDATE sales_reps SET address = $1 WHERE id = $2 AND NULLIF(btrim(address), '''') IS NULL'
        USING btrim(v_c.address), v_rep;
    END IF;

    -- 2. Off the Distributor lists, unless something is still open on the account.
    v_why := NULL;
    IF COALESCE(v_c.outstanding_balance, 0) > 0 THEN
      v_why := format('owes %s', v_c.outstanding_balance);
    ELSIF COALESCE(v_c.credit_balance, 0) > 0 THEN
      v_why := format('has %s paid in advance', v_c.credit_balance);
    ELSIF EXISTS (SELECT 1 FROM sales WHERE customer_id = v_c.id AND status = 'pending_approval' AND deleted_at IS NULL) THEN
      v_why := 'has a sale waiting for approval';
    ELSE
      v_containers := 0;
      IF to_regclass('public.container_balances') IS NOT NULL THEN
        EXECUTE 'SELECT COALESCE(SUM(balance), 0) FROM container_balances WHERE holder_type = ''customer'' AND holder_id = $1'
          INTO v_containers USING v_c.id;
      END IF;
      IF v_containers > 0 THEN
        v_why := format('holds %s container(s)', v_containers);
      END IF;
    END IF;

    IF v_why IS NULL THEN
      UPDATE customers
         SET removed_at = now(), removed_by = auth.uid(),
             removed_reason = 'Moved to Marketers (Lugbe, 2026-12-04)',
             registered = false, updated_at = now()
       WHERE id = v_c.id;
    END IF;

    INSERT INTO audit_logs (user_id, factory_id, action, entity, entity_id, old_value, new_value)
    VALUES (auth.uid(), v_f, 'distributor_to_marketer', 'customers', v_c.id::text,
            jsonb_build_object('customer', v_c.name, 'registered', v_c.registered),
            jsonb_build_object('sales_rep_id', v_rep, 'marketer_added', v_new,
                               'distributor_removed', v_why IS NULL, 'kept_because', v_why,
                               'reason', 'Distributor moved to Marketers, Lugbe (user, 2026-12-04)'));

    IF v_why IS NULL THEN
      RAISE NOTICE '%: now a Lugbe marketer (%), off the Distributor list', v_c.name,
        CASE WHEN v_new THEN 'added' ELSE 'already there, made active' END;
    ELSE
      RAISE NOTICE '%: now a Lugbe marketer (%), but still on the Distributor list -- he % (settle it, then run this again)',
        v_c.name, CASE WHEN v_new THEN 'added' ELSE 'already there, made active' END, v_why;
    END IF;
  END LOOP;
END $$;

NOTIFY pgrst, 'reload schema';
