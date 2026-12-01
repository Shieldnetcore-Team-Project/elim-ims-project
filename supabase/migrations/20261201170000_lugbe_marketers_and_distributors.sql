-- ============================================================================
-- Lugbe: Distributor/Office Delivery customers (131) and marketers (6),
-- with phone numbers and addresses (1 Dec 2026)
-- ----------------------------------------------------------------------------
-- User (2026-12-01): add the factory's customer list (131 names, with phone
-- numbers and addresses) to the dropdowns used when posting, in Lugbe; then
-- "extract these from the entire list and add them to the marketers page and
-- their contact numbers too": Cheers Benson, Ameh Samuel ("Ahmed Samuel"),
-- Ezra Daniel, Usman Stephen, Obinna Kalu and Success Okoli ("Success").
--   * every name: a Distributor/Office Delivery customer (customers,
--     registered) -- Post -> Distributors;
--   * those 6: also a marketer (sales_reps, kind 'rep', active) -- the
--     Marketers page and Post to Marketer.
-- Exactly what the Warehouse's own "+ Add distributor" / "+ New marketer"
-- create. Balances start at zero.
-- Phones: placeholders ("080", "0" -- fewer than 7 digits) are left blank.
-- Registered customers may not share a phone in a factory
-- (trg_customers_no_duplicate_phone): a customer whose number another Lugbe
-- customer already has is added without it (reported).
-- A name Lugbe already has (ignoring case, spaces and punctuation) is not
-- added again; its missing phone / address is filled in.
-- Lugbe only: Kubwa's customers and marketers are not read or written. Safe
-- to run again. Audit-logged.
-- ============================================================================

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
  v_shared int := 0;
BEGIN
  IF v_f IS NULL THEN
    RAISE EXCEPTION 'Lugbe Factory not found -- nothing changed';
  END IF;

  FOR v_row IN SELECT btrim(n) AS name, p AS phone, NULLIF(btrim(a), '') AS address, m AS marketer FROM (VALUES
    ('Retail shop', '07066851602', 'Lugbe', false),
    ('Lugbe Depot', '08030607611', 'Lugbe', false),
    ('Cheers Benson', '08068260276', 'Lugbe', true ),
    ('Mr Michael', '08035124152', 'Kubwa', false),
    ('Moses Samuel', '08078250831', 'Lugbe', false),
    ('R & R Global', '08064644644', 'Lugbe', false),
    ('Ugbede Agono', '08063199517', 'Kubwa', false),
    ('Mrs Tosin', '08035719142', 'Kubwa', false),
    ('Courage Omohan', '08066859776', 'Kubwa', false),
    ('Mr Solomon', '08095667096', 'Kubwa', false),
    ('Mr Eugene Osi', '08062556058', 'Kubwa', false),
    ('Daniel Wali', '09033767614', 'Kubwa', false),
    ('Monday Andrew Oche', '08140049133', 'Kubwa', false),
    ('Zimako Global Services Ltd', '08059110823', 'Aco Estate', false),
    ('Dunamis Restaurant', '08162126236', 'Lugbe', false),
    ('Jomels Store', '08028820630', 'Gwarimpa', false),
    ('Dunamis Patmos Villa', '08146517007', 'Lugbe', false),
    ('Elim Jos', '080', 'Jos Factory', false),
    ('Dunamis Area 1', '08028852830', 'Area 1', false),
    ('Food Bank', '08135352535', 'Effab Global Estate', false),
    ('Mr Mohammed Suleiman', '08065258250', 'Apo', false),
    ('Raphael Felix', '09036109851', 'Kubwa', false),
    ('Oserons', '080', 'Kubwa', false),
    ('Kubwa Marketers', '080', 'Lugbe Market Awareness', false),
    ('Michael Emmanuel', '09031299122', 'Lugbe', false),
    ('Usman Stephen', '08139752725/ 09028455146', 'Lugbe', true ),
    ('Dunamis Hospitality', '08035866461', 'Dunamis Lugbe', false),
    ('Mr Segun', '08031970480', 'Lugbe', false),
    ('Ifeanyi David', '08035620315/08166446563', 'Kubwa', false),
    ('Mrs Yinka', '08032252728', 'Kubwa', false),
    ('Welfare Dept. Dunamis', '08033278161', 'Lugbe', false),
    ('Kubwa Factory', '08108489802', 'Elim Kubwa', false),
    ('Jusy Enterprises', '08036569715', 'Kafancha', false),
    ('Luke Dim', '07064859279', 'Wuse 2', false),
    ('Mr Odey Elim', '09026905017', 'Kubwa Factory', false),
    ('Success Okoli', '07069574094', 'Kubwa', true ),
    ('IKP Store', '08065767819', 'Lugbe', false),
    ('Pastor''s Office Dunamis', '080', 'Glory Dome Lugbe', false),
    ('Abiodun Abdulazeez', '08062408752', 'Kubwa', false),
    ('Chiemezie Obike', '09015758703', 'Lugbe', false),
    ('Multi-Facet', '080', 'Jabi', false),
    ('Labak-Layor Nig. Ltd', '08035874168', 'Garki', false),
    ('Tastia Restaurant', '080', 'Gwarimpa', false),
    ('Dunamis Pastries', '08161247001', 'Dunamis', false),
    ('Dunamis Evangelism Dept.', '080', 'Glory Doom', false),
    ('Dunamis Ushering Dept.', '080', 'Glory Dome', false),
    ('Chika Restaurant', '07030969895', 'Lugbe', false),
    ('Nill', '070', 'Kubwa', false),
    ('Next Cash & Carry', '080', 'Jahi', false),
    ('Bethel Methodist Church', '08166731353', 'Lugbe', false),
    ('IHVN H/Q', '08053944535', 'Jabi Abuja', false),
    ('Mr Aminu Farid', '08022006315', 'Wuse Abuja.', false),
    ('Asema Solomon', '08067300348', 'Lugbe', false),
    ('Mrs Raymond', '08036014538', 'Utako Market', false),
    ('Terdue Global Innovation Ltd.', '08140154367', 'Dawaki', false),
    ('LAWFORDE', '09164180641', 'KUBWA', false),
    ('Gift Dzever', '07044578062', 'Lugbe', false),
    ('Emmanuel', '080', 'Dawaki', false),
    ('Unique A.A', '08033426402', 'Kubwa', false),
    ('Ameh Samuel', '08061902582', 'Lugbe', true ),
    ('Elim Dutse Market Outlet', '08092005252', 'Dutse', false),
    ('I.C Investment Nig. Ltd.', '09164233232', 'Kuje', false),
    ('Sajumah Plaza', '07066165561', 'Gwagwalada', false),
    ('BAKANGIZO Pharmacy and Stores', '080', 'Warehouse Jahi', false),
    ('UNNEX SUPERMARKET', '08086450710', 'Wuye', false),
    ('Market Square', '07064552676/08137513015', 'Kuje', false),
    ('Idowu Emmanuel Adeyemi', '09036461904', 'Kaduna Central Market', false),
    ('Sajuma Plaza Kuje', '07035871855', 'Kuje', false),
    ('LENMWAKAT VENTURES', '07038442392', 'Apo', false),
    ('EBEANO WUSE', '08166076991', 'WUSE II', false),
    ('2K SUPERMARKET', '07086213208', 'KADO ESTATE', false),
    ('VALUEMART WAREHOUSE', '09088758757/09082000012', 'WUYE', false),
    ('Michael David/Ayodeji Balogun', '08123870687/08162129436', 'Kubwa', false),
    ('H-Medix', '08060457395', 'Kubwa', false),
    ('Ezenwa Samuel', '09114550359', 'Lugbe', false),
    ('PRINCE EBEANO LOKO', '09034498335', 'Lokongoma', false),
    ('BIG IDEA', '090', 'Gwarinpa', false),
    ('Obinna Kalu', '09035773725', 'Lugbe', true ),
    ('FAXX STORES & TRADING LTD.', '08035279369', 'Gudu Warehouse DC. Plot10, Sector Centre D District, Cadastral Zone B18, Gudu District. Lock-Up Shop', false),
    ('I. C WORLD EMPHORIA', '08035082240', 'GWARIMPA', false),
    ('MAXCARE SUPERMARKET', '08032550478', 'LOKONGOMA', false),
    ('Classic Supermarket', '08140006567', 'Gwarinmpa', false),
    ('OLIVE & ECHEZ', '090', 'Kubwa', false),
    ('Malla Ovye', '09020566631', 'Kubwa', false),
    ('CITY MART', '09047669445', 'Gwagwalada', false),
    ('ALL PURPOSE', '07014976710', 'KUBWA', false),
    ('IJAY-CEE GROCERIES & STORES', '07034929102', 'LIFE CAMP', false),
    ('Health Trust Pharmacy & Stores', '07038730251', 'WUSE II', false),
    ('NISSMUM', '08068896000', 'Maitama', false),
    ('FICO', '09061621279', 'KUBWA', false),
    ('PAULINE ALASA', '08133888876', 'LOKONGOMA', false),
    ('Emmanuel Matthew', '09120700427', 'KUBWA', false),
    ('Family Wellness', '08033628855', 'Life Camp', false),
    ('4 U SUPERMARKET', '0', 'WUSE 2', false),
    ('Dunamis Children Dept.', '08037880902', 'Lugbe', false),
    ('ANDERSON STORE', '08147492751', 'NEW KARU', false),
    ('OINTMENT VENTURES LIMITED', '080', 'GARKI', false),
    ('OINTMENT', '08039144479', 'Dawaki', false),
    ('NADREN', '08032477246', 'PHASE 4 BY UBA KUBWA', false),
    ('NGO BIBI', '08033141287', 'DAWAKI', false),
    ('COST CUTTER', '09077255760', 'WUSE ZONE II', false),
    ('MUS-MAH VENTURES', '08037860886', 'GWARIMPA', false),
    ('CHERRYHILL', '09064429286', 'GWARIMPA', false),
    ('MORE GRACE', '08061538770', 'Dakwa', false),
    ('G WORLD', '0904174539', 'FHA KUBWA', false),
    ('NYANYAN STORE', '08061670882', 'NYANYAN', false),
    ('SUNITEM', '09077255760', 'DAWAKI', false),
    ('KALAHARI ENG. LTD.', '07080568843', 'ADO', false),
    ('OSMART PHARMACY AND STORE', '07030672214', 'DAWAKI', false),
    ('DE-GOLDEN ENTERPRISES', '08066878905', 'Lugbe', false),
    ('Ezra Daniel', '09045448065', 'Lugbe', true ),
    ('JUDE', '07060669935', 'Dutse', false),
    ('PRINCE EBEANO GUDU', '07078711937', 'GUDU', false),
    ('BULMUF', '08038879848', 'Garki', false),
    ('RAHAMA HUB', '09133389987', 'Asokoro', false),
    ('Madam Patricia', '08034851556', 'IDDO', false),
    ('MADAM FLOURISH', '08160066597', 'APO', false),
    ('Chukwu Francis', '08066841837', 'Gudu', false),
    ('HILLCREST MALL', '08038227877', 'Lokogoma', false),
    ('BAKANGIZO LOKOGOMA', '09137388370', 'Lokogoma', false),
    ('Dunamis Bookshop', '08133827376', 'Glory Dome', false),
    ('TOPBRASS Ent. Ltd', '07033481595', 'Lugbe', false),
    ('Blueberry Supermarket', '080', 'Maitama', false),
    ('Ambina', '080', 'Kubwa', false),
    ('SKYBLISS', '080', 'Gwarimpa', false),
    ('Godwin', '07026523131', 'Kubwa', false),
    ('Sunday Obele', '07065949039', 'Kubwa', false),
    ('HIMART', '080', 'Gwarinpa', false),
    ('PENNY WISE', '080', 'FHA Kubwa', false),
    ('Dunamis Convention', '080', 'Lugbe', false),
    ('REMLECK', '08035950490', 'Lugbe', false)
  ) AS t(n, p, a, m)
  LOOP
    v_key := lower(regexp_replace(v_row.name, '[^a-zA-Z0-9]', '', 'g'));
    v_phone := CASE WHEN length(regexp_replace(COALESCE(v_row.phone, ''), '[^0-9]', '', 'g')) < 7 THEN NULL
                    ELSE btrim(v_row.phone) END;

    -- Marketer: only the 6.
    IF v_row.marketer THEN
      v_rep := (SELECT r.id FROM sales_reps r WHERE r.factory_id = v_f AND r.kind = 'rep'
                 AND lower(regexp_replace(r.full_name, '[^a-zA-Z0-9]', '', 'g')) = v_key
               ORDER BY r.created_at LIMIT 1);
      IF v_rep IS NULL THEN
        v_rep := gen_random_uuid();
        INSERT INTO sales_reps (id, factory_id, full_name, phone, status, kind)
        VALUES (v_rep, v_f, v_row.name, v_phone, 'active', 'rep');
        v_reps := v_reps + 1;
        RAISE NOTICE 'MARKETER  % (%)', v_row.name, COALESCE(v_phone, 'no phone');
      ELSIF v_phone IS NOT NULL AND (SELECT NULLIF(btrim(phone), '') FROM sales_reps WHERE id = v_rep) IS NULL THEN
        UPDATE sales_reps SET phone = v_phone, updated_at = now() WHERE id = v_rep;
      END IF;
      IF v_has_addr AND v_row.address IS NOT NULL THEN
        EXECUTE 'UPDATE sales_reps SET address = $1 WHERE id = $2 AND NULLIF(btrim(address), '''') IS NULL'
          USING v_row.address, v_rep;
      END IF;
    END IF;

    -- Distributor / Office Delivery customer (no shared phone in a factory).
    IF v_phone IS NOT NULL AND EXISTS (
         SELECT 1 FROM customers c WHERE c.factory_id = v_f AND c.registered
            AND lower(regexp_replace(c.name, '[^a-zA-Z0-9]', '', 'g')) <> v_key
            AND public._norm_phone(c.phone) = public._norm_phone(v_phone)) THEN
      RAISE NOTICE 'SHARED PHONE  % -- % is already another Lugbe customer''s number; customer added without it',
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
          jsonb_build_object('marketers_added', v_reps, 'distributors_added', v_custs, 'shared_phones', v_shared,
                             'names', 131, 'reason', 'Lugbe distributors with contacts, 6 marketers (user, 2026-12-01)'));
  RAISE NOTICE 'Lugbe: % marketers and % Distributor/Office Delivery customers added (of 131 names; the rest already existed), % shared phone(s)',
    v_reps, v_custs, v_shared;
END $$;
