-- ============================================================================
-- Lugbe: marketers and Distributor/Office Delivery customers (1 Dec 2026)
-- ----------------------------------------------------------------------------
-- User (2026-12-01): add these 131 names to the dropdowns so the Warehouse
-- can pick them when posting -- as marketers AND as Distributor/Office
-- Delivery customers (answers: Lugbe only; both lists; no balances), with
-- their phone numbers and addresses from the user's list. For each name, in Lugbe Factory:
--   * a marketer (sales_reps, kind 'rep', active) -- Post to Marketer;
--   * a Distributor/Office Delivery customer (customers, registered) --
--     Post -> Distributors.
-- Exactly what the Warehouse's own "+ New marketer" / "+ Add distributor"
-- create. Balances start at zero.
-- Phones: placeholders ("080", "0" -- fewer than 7 digits) are left blank.
-- Registered customers may not share a phone in a factory
-- (trg_customers_no_duplicate_phone): a customer whose number another Lugbe
-- customer already has is added without it (reported); the marketer keeps it.
-- A name Lugbe already has gets its missing phone / address filled in.
-- A name Lugbe already has in that list (ignoring case, spaces and
-- punctuation; for marketers, any kind -- e.g. the Retail Shop outlet) is
-- left alone, so nothing is duplicated. Lugbe only: Kubwa's marketers and
-- customers are not read or written. Safe to run again. Audit-logged.
--
-- Marketer codes past 99 (found while testing this: the list takes Lugbe
-- past 100 marketers). _next_sales_rep_code padded with lpad(n, 2), and lpad
-- CUTS longer text: marketer 100 became "SR-10", which already exists, so
-- adding a marketer failed. Codes 1-99 come out exactly as before (SR-01 ...
-- SR-99); from 100 the full number is kept (SR-100, SR-101 ...). Otherwise as
-- 20261015170000. A factory is affected only once it passes 99 marketers.
-- ============================================================================

CREATE OR REPLACE FUNCTION public._next_sales_rep_code(p_factory uuid, p_kind text)
RETURNS text LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $f$
DECLARE
  v_prefix text := CASE WHEN p_kind = 'outlet' THEN 'OUTLET-' ELSE 'SR-' END;
  v_next integer;
BEGIN
  -- One numbering at a time per factory, so two inserts can't take the same code.
  PERFORM pg_advisory_xact_lock(hashtext('sales_reps_code:' || p_factory::text));
  v_next := (SELECT COALESCE(MAX(substring(code FROM length(v_prefix) + 1)::integer), 0) + 1
               FROM sales_reps
              WHERE factory_id = p_factory
                AND code ~ ('^' || v_prefix || '[0-9]+$'));
  RETURN v_prefix || CASE WHEN v_next < 10 THEN lpad(v_next::text, 2, '0') ELSE v_next::text END;
END;
$f$;
REVOKE ALL ON FUNCTION public._next_sales_rep_code(uuid, text) FROM PUBLIC, anon, authenticated;

DO $$
DECLARE
  v_f uuid := (SELECT id FROM factories WHERE code = 'lugbe');
  v_row record;
  v_key text;
  v_phone text;
  v_rep uuid;
  v_cust uuid;
  v_has_addr boolean := EXISTS (SELECT 1 FROM information_schema.columns
                                 WHERE table_schema = 'public' AND table_name = 'sales_reps' AND column_name = 'address');
  v_reps int := 0;
  v_custs int := 0;
  v_filled int := 0;
  v_shared int := 0;
BEGIN
  IF v_f IS NULL THEN
    RAISE EXCEPTION 'Lugbe Factory not found -- nothing changed';
  END IF;

  FOR v_row IN SELECT btrim(n) AS name, p AS phone, NULLIF(btrim(a), '') AS address FROM (VALUES
    ('Retail shop', '07066851602', 'Lugbe'),
    ('Lugbe Depot', '08030607611', 'Lugbe'),
    ('Cheers Benson', '08068260276', 'Lugbe'),
    ('Mr Michael', '08035124152', 'Kubwa'),
    ('Moses Samuel', '08078250831', 'Lugbe'),
    ('R & R Global', '08064644644', 'Lugbe'),
    ('Ugbede Agono', '08063199517', 'Kubwa'),
    ('Mrs Tosin', '08035719142', 'Kubwa'),
    ('Courage Omohan', '08066859776', 'Kubwa'),
    ('Mr Solomon', '08095667096', 'Kubwa'),
    ('Mr Eugene Osi', '08062556058', 'Kubwa'),
    ('Daniel Wali', '09033767614', 'Kubwa'),
    ('Monday Andrew Oche', '08140049133', 'Kubwa'),
    ('Zimako Global Services Ltd', '08059110823', 'Aco Estate'),
    ('Dunamis Restaurant', '08162126236', 'Lugbe'),
    ('Jomels Store', '08028820630', 'Gwarimpa'),
    ('Dunamis Patmos Villa', '08146517007', 'Lugbe'),
    ('Elim Jos', '080', 'Jos Factory'),
    ('Dunamis Area 1', '08028852830', 'Area 1'),
    ('Food Bank', '08135352535', 'Effab Global Estate'),
    ('Mr Mohammed Suleiman', '08065258250', 'Apo'),
    ('Raphael Felix', '09036109851', 'Kubwa'),
    ('Oserons', '080', 'Kubwa'),
    ('Kubwa Marketers', '080', 'Lugbe Market Awareness'),
    ('Michael Emmanuel', '09031299122', 'Lugbe'),
    ('Usman Stephen', '08139752725/ 09028455146', 'Lugbe'),
    ('Dunamis Hospitality', '08035866461', 'Dunamis Lugbe'),
    ('Mr Segun', '08031970480', 'Lugbe'),
    ('Ifeanyi David', '08035620315/08166446563', 'Kubwa'),
    ('Mrs Yinka', '08032252728', 'Kubwa'),
    ('Welfare Dept. Dunamis', '08033278161', 'Lugbe'),
    ('Kubwa Factory', '08108489802', 'Elim Kubwa'),
    ('Jusy Enterprises', '08036569715', 'Kafancha'),
    ('Luke Dim', '07064859279', 'Wuse 2'),
    ('Mr Odey Elim', '09026905017', 'Kubwa Factory'),
    ('Success Okoli', '07069574094', 'Kubwa'),
    ('IKP Store', '08065767819', 'Lugbe'),
    ('Pastor''s Office Dunamis', '080', 'Glory Dome Lugbe'),
    ('Abiodun Abdulazeez', '08062408752', 'Kubwa'),
    ('Chiemezie Obike', '09015758703', 'Lugbe'),
    ('Multi-Facet', '080', 'Jabi'),
    ('Labak-Layor Nig. Ltd', '08035874168', 'Garki'),
    ('Tastia Restaurant', '080', 'Gwarimpa'),
    ('Dunamis Pastries', '08161247001', 'Dunamis'),
    ('Dunamis Evangelism Dept.', '080', 'Glory Doom'),
    ('Dunamis Ushering Dept.', '080', 'Glory Dome'),
    ('Chika Restaurant', '07030969895', 'Lugbe'),
    ('Nill', '070', 'Kubwa'),
    ('Next Cash & Carry', '080', 'Jahi'),
    ('Bethel Methodist Church', '08166731353', 'Lugbe'),
    ('IHVN H/Q', '08053944535', 'Jabi Abuja'),
    ('Mr Aminu Farid', '08022006315', 'Wuse Abuja.'),
    ('Asema Solomon', '08067300348', 'Lugbe'),
    ('Mrs Raymond', '08036014538', 'Utako Market'),
    ('Terdue Global Innovation Ltd.', '08140154367', 'Dawaki'),
    ('LAWFORDE', '09164180641', 'KUBWA'),
    ('Gift Dzever', '07044578062', 'Lugbe'),
    ('Emmanuel', '080', 'Dawaki'),
    ('Unique A.A', '08033426402', 'Kubwa'),
    ('Ameh Samuel', '08061902582', 'Lugbe'),
    ('Elim Dutse Market Outlet', '08092005252', 'Dutse'),
    ('I.C Investment Nig. Ltd.', '09164233232', 'Kuje'),
    ('Sajumah Plaza', '07066165561', 'Gwagwalada'),
    ('BAKANGIZO Pharmacy and Stores', '080', 'Warehouse Jahi'),
    ('UNNEX SUPERMARKET', '08086450710', 'Wuye'),
    ('Market Square', '07064552676/08137513015', 'Kuje'),
    ('Idowu Emmanuel Adeyemi', '09036461904', 'Kaduna Central Market'),
    ('Sajuma Plaza Kuje', '07035871855', 'Kuje'),
    ('LENMWAKAT VENTURES', '07038442392', 'Apo'),
    ('EBEANO WUSE', '08166076991', 'WUSE II'),
    ('2K SUPERMARKET', '07086213208', 'KADO ESTATE'),
    ('VALUEMART WAREHOUSE', '09088758757/09082000012', 'WUYE'),
    ('Michael David/Ayodeji Balogun', '08123870687/08162129436', 'Kubwa'),
    ('H-Medix', '08060457395', 'Kubwa'),
    ('Ezenwa Samuel', '09114550359', 'Lugbe'),
    ('PRINCE EBEANO LOKO', '09034498335', 'Lokongoma'),
    ('BIG IDEA', '090', 'Gwarinpa'),
    ('Obinna Kalu', '09035773725', 'Lugbe'),
    ('FAXX STORES & TRADING LTD.', '08035279369', 'Gudu Warehouse DC. Plot10, Sector Centre D District, Cadastral Zone B18, Gudu District. Lock-Up Shop'),
    ('I. C WORLD EMPHORIA', '08035082240', 'GWARIMPA'),
    ('MAXCARE SUPERMARKET', '08032550478', 'LOKONGOMA'),
    ('Classic Supermarket', '08140006567', 'Gwarinmpa'),
    ('OLIVE & ECHEZ', '090', 'Kubwa'),
    ('Malla Ovye', '09020566631', 'Kubwa'),
    ('CITY MART', '09047669445', 'Gwagwalada'),
    ('ALL PURPOSE', '07014976710', 'KUBWA'),
    ('IJAY-CEE GROCERIES & STORES', '07034929102', 'LIFE CAMP'),
    ('Health Trust Pharmacy & Stores', '07038730251', 'WUSE II'),
    ('NISSMUM', '08068896000', 'Maitama'),
    ('FICO', '09061621279', 'KUBWA'),
    ('PAULINE ALASA', '08133888876', 'LOKONGOMA'),
    ('Emmanuel Matthew', '09120700427', 'KUBWA'),
    ('Family Wellness', '08033628855', 'Life Camp'),
    ('4 U SUPERMARKET', '0', 'WUSE 2'),
    ('Dunamis Children Dept.', '08037880902', 'Lugbe'),
    ('ANDERSON STORE', '08147492751', 'NEW KARU'),
    ('OINTMENT VENTURES LIMITED', '080', 'GARKI'),
    ('OINTMENT', '08039144479', 'Dawaki'),
    ('NADREN', '08032477246', 'PHASE 4 BY UBA KUBWA'),
    ('NGO BIBI', '08033141287', 'DAWAKI'),
    ('COST CUTTER', '09077255760', 'WUSE ZONE II'),
    ('MUS-MAH VENTURES', '08037860886', 'GWARIMPA'),
    ('CHERRYHILL', '09064429286', 'GWARIMPA'),
    ('MORE GRACE', '08061538770', 'Dakwa'),
    ('G WORLD', '0904174539', 'FHA KUBWA'),
    ('NYANYAN STORE', '08061670882', 'NYANYAN'),
    ('SUNITEM', '09077255760', 'DAWAKI'),
    ('KALAHARI ENG. LTD.', '07080568843', 'ADO'),
    ('OSMART PHARMACY AND STORE', '07030672214', 'DAWAKI'),
    ('DE-GOLDEN ENTERPRISES', '08066878905', 'Lugbe'),
    ('Ezra Daniel', '09045448065', 'Lugbe'),
    ('JUDE', '07060669935', 'Dutse'),
    ('PRINCE EBEANO GUDU', '07078711937', 'GUDU'),
    ('BULMUF', '08038879848', 'Garki'),
    ('RAHAMA HUB', '09133389987', 'Asokoro'),
    ('Madam Patricia', '08034851556', 'IDDO'),
    ('MADAM FLOURISH', '08160066597', 'APO'),
    ('Chukwu Francis', '08066841837', 'Gudu'),
    ('HILLCREST MALL', '08038227877', 'Lokogoma'),
    ('BAKANGIZO LOKOGOMA', '09137388370', 'Lokogoma'),
    ('Dunamis Bookshop', '08133827376', 'Glory Dome'),
    ('TOPBRASS Ent. Ltd', '07033481595', 'Lugbe'),
    ('Blueberry Supermarket', '080', 'Maitama'),
    ('Ambina', '080', 'Kubwa'),
    ('SKYBLISS', '080', 'Gwarimpa'),
    ('Godwin', '07026523131', 'Kubwa'),
    ('Sunday Obele', '07065949039', 'Kubwa'),
    ('HIMART', '080', 'Gwarinpa'),
    ('PENNY WISE', '080', 'FHA Kubwa'),
    ('Dunamis Convention', '080', 'Lugbe'),
    ('REMLECK', '08035950490', 'Lugbe')
  ) AS t(n, p, a)
  LOOP
    v_key := lower(regexp_replace(v_row.name, '[^a-zA-Z0-9]', '', 'g'));
    v_phone := CASE WHEN length(regexp_replace(COALESCE(v_row.phone, ''), '[^0-9]', '', 'g')) < 7 THEN NULL
                    ELSE btrim(v_row.phone) END;

    -- Marketer.
    v_rep := (SELECT r.id FROM sales_reps r WHERE r.factory_id = v_f
               AND lower(regexp_replace(r.full_name, '[^a-zA-Z0-9]', '', 'g')) = v_key
             ORDER BY (r.kind = 'rep') DESC, r.created_at LIMIT 1);
    IF v_rep IS NULL THEN
      v_rep := gen_random_uuid();
      INSERT INTO sales_reps (id, factory_id, full_name, phone, status, kind)
      VALUES (v_rep, v_f, v_row.name, v_phone, 'active', 'rep');
      v_reps := v_reps + 1;
    ELSIF v_phone IS NOT NULL AND (SELECT NULLIF(btrim(phone), '') FROM sales_reps WHERE id = v_rep) IS NULL THEN
      UPDATE sales_reps SET phone = v_phone, updated_at = now() WHERE id = v_rep;
      v_filled := v_filled + 1;
    END IF;
    IF v_has_addr AND v_row.address IS NOT NULL THEN
      EXECUTE 'UPDATE sales_reps SET address = $1 WHERE id = $2 AND NULLIF(btrim(address), '''') IS NULL'
        USING v_row.address, v_rep;
    END IF;

    -- Distributor / Office Delivery customer (no shared phone in a factory).
    IF v_phone IS NOT NULL AND EXISTS (
         SELECT 1 FROM customers c WHERE c.factory_id = v_f AND c.registered
            AND lower(regexp_replace(c.name, '[^a-zA-Z0-9]', '', 'g')) <> v_key
            AND public._norm_phone(c.phone) = public._norm_phone(v_phone)) THEN
      RAISE NOTICE 'SHARED PHONE  % -- % is already another Lugbe customer''s number; customer added without it (the marketer keeps it)',
        v_row.name, v_phone;
      v_shared := v_shared + 1;
      v_phone := NULL;
    END IF;
    v_cust := (SELECT c.id FROM customers c WHERE c.factory_id = v_f
                AND lower(regexp_replace(c.name, '[^a-zA-Z0-9]', '', 'g')) = v_key
              ORDER BY c.registered DESC, c.created_at LIMIT 1);
    IF v_cust IS NULL THEN
      INSERT INTO customers (factory_id, name, phone, address, registered)
      VALUES (v_f, v_row.name, v_phone, v_row.address, true);
      v_custs := v_custs + 1;
    ELSE
      UPDATE customers
         SET phone = COALESCE(NULLIF(btrim(phone), ''), v_phone),
             address = COALESCE(NULLIF(btrim(address), ''), v_row.address),
             updated_at = now()
       WHERE id = v_cust
         AND ((NULLIF(btrim(phone), '') IS NULL AND v_phone IS NOT NULL)
              OR (NULLIF(btrim(address), '') IS NULL AND v_row.address IS NOT NULL));
    END IF;
  END LOOP;

  INSERT INTO audit_logs (user_id, factory_id, action, entity, entity_id, new_value)
  VALUES (auth.uid(), v_f, 'create', 'sales_reps,customers', 'LUGBE-PARTIES-2026-12-01',
          jsonb_build_object('marketers_added', v_reps, 'distributors_added', v_custs,
                             'phones_filled', v_filled, 'shared_phones', v_shared,
                             'names', 131, 'reason', 'Lugbe posting dropdowns with contacts (user, 2026-12-01)'));
  RAISE NOTICE 'Lugbe: % marketers and % Distributor/Office Delivery customers added (of 131 names; the rest already existed), % shared phone(s)',
    v_reps, v_custs, v_shared;
END $$;
