-- ============================================================================
-- Employees: the salary sheet's fields, and Lugbe's 59 staff (Nov 2026 sheet)
-- ----------------------------------------------------------------------------
-- User (2026-12-04): "add these staffs in employee page with their net pay,
-- account number and bank ... use this instead it has all the details of
-- each staff, add the field that are not in the system" -- the "Elim Staff
-- Salary To Bank For November 2026" sheet and the payroll sheet behind it:
--   Name, Account no., Appointment date, Basic, Housing, Transport, Hazard,
--   Medical, Add. Savings, Gross Pay, PAYE, Loan/Advance, Annual Savings,
--   Other Ded., Net Pay, Bank; staff grouped by section.
--
-- 1. employees gains what it lacked -- for every factory (Kubwa, Lugbe, Jos);
--    all default 0 / empty, so every
--    existing employee -- Kubwa included -- is paid exactly as before):
--      hazard_allowance    "Hazard"            (added to gross)
--      additional_savings  "Add. Savings"      (added to gross)
--      paye_monthly        "PAYE"              (deducted)
--      savings_deduction   "Annual Savings"    (deducted each month)
--      account_name        the name on the bank account, when it is not
--                          the staff member's own -- the sheet writes it in
--                          brackets, e.g. "CHUKWURAH BLESSING (Chalbyen
--                          Oliver)" is paid into Chalbyen Oliver's account.
--    Net pay = gross - PAYE - savings - (loans / fines / advances that month).
--    Loan/Advance and Other Ded. stay where they are: Staff Loans and
--    Fines/Contributions on the employee, applied by payroll.
-- 2. payroll keeps hazard / add. savings / savings on each run, and
--    process_payroll adds them (PAYE and savings default to the employee's).
-- 3. Lugbe's 59 staff, in Lugbe Factory only. Department = the sheet's
--    section; employment date = appointment date; the "Production Staff
--    (Sachet)" three have only a gross on the sheet, kept as basic. Bank
--    from the bank sheet (ZENITH for 5, UBA for the rest).
--    A staff member Lugbe already has (same name, case/spaces ignored) is
--    left as it is and listed. Safe to run again. Audit-logged.
--
-- Paste into the Supabase SQL Editor (choose "run without RLS" if asked).
-- ============================================================================

-- ============ 1. New employee fields ============
ALTER TABLE public.employees
  ADD COLUMN IF NOT EXISTS hazard_allowance   numeric(14,2) NOT NULL DEFAULT 0,
  ADD COLUMN IF NOT EXISTS additional_savings numeric(14,2) NOT NULL DEFAULT 0,
  ADD COLUMN IF NOT EXISTS paye_monthly       numeric(14,2) NOT NULL DEFAULT 0,
  ADD COLUMN IF NOT EXISTS savings_deduction  numeric(14,2) NOT NULL DEFAULT 0,
  ADD COLUMN IF NOT EXISTS account_name       text;

-- ============ 2. Payroll runs keep them ============
ALTER TABLE public.payroll
  ADD COLUMN IF NOT EXISTS hazard_allowance   numeric(14,2) NOT NULL DEFAULT 0,
  ADD COLUMN IF NOT EXISTS additional_savings numeric(14,2) NOT NULL DEFAULT 0,
  ADD COLUMN IF NOT EXISTS savings            numeric(14,2) NOT NULL DEFAULT 0;

CREATE OR REPLACE FUNCTION public.process_payroll(payload jsonb)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE
  v_uid uuid := auth.uid();
  v_factory uuid := (payload->>'factory_id')::uuid;
  v_employee_id uuid := (payload->>'employee_id')::uuid;
  v_month int := (payload->>'period_month')::int;
  v_year int := (payload->>'period_year')::int;
  v_overtime numeric := COALESCE((payload->>'overtime')::numeric, 0);
  v_paye numeric;
  v_savings numeric;
  v_pension numeric := COALESCE((payload->>'pension')::numeric, 0);
  v_advance numeric := COALESCE((payload->>'advance')::numeric, 0);
  v_manual_other numeric := COALESCE((payload->>'other_deductions')::numeric, 0);
  v_method payment_method := COALESCE((payload->>'payment_method')::payment_method, 'transfer');
  v_emp employees%ROWTYPE;
  v_gross numeric; v_net numeric; v_id uuid;
  v_loan staff_loans%ROWTYPE;
  v_this numeric;
  v_loan_ded numeric := 0;
  v_adj_ded numeric := 0;
  v_other_total numeric;
BEGIN
  IF NOT public.has_permission(v_uid, 'payroll'::module_key, 'submit'::action_key) THEN RAISE EXCEPTION 'Insufficient permissions'; END IF;
  IF v_factory IS NULL THEN RAISE EXCEPTION 'factory_id required'; END IF;
  IF v_month IS NULL OR v_month < 1 OR v_month > 12 THEN RAISE EXCEPTION 'period_month must be 1-12'; END IF;
  IF v_year IS NULL THEN RAISE EXCEPTION 'period_year required'; END IF;

  SELECT * INTO v_emp FROM employees WHERE id = v_employee_id AND factory_id = v_factory;
  IF NOT FOUND THEN RAISE EXCEPTION 'Employee not found in this factory'; END IF;

  -- PAYE and savings as typed on the run, else the employee's (2026-12-04).
  v_paye := COALESCE((payload->>'paye')::numeric, v_emp.paye_monthly, 0);
  v_savings := COALESCE((payload->>'savings')::numeric, v_emp.savings_deduction, 0);

  IF EXISTS (
    SELECT 1 FROM payroll
    WHERE employee_id = v_employee_id AND period_month = v_month AND period_year = v_year
      AND status IN ('pending_approval','approved','posted')
  ) THEN
    RAISE EXCEPTION 'A payroll run for this employee and period already exists';
  END IF;

  v_gross := v_emp.basic_salary + COALESCE(v_emp.housing_allowance,0) + COALESCE(v_emp.transport_allowance,0)
           + COALESCE(v_emp.meal_allowance,0) + COALESCE(v_emp.medical_allowance,0) + COALESCE(v_emp.other_allowances,0)
           + COALESCE(v_emp.hazard_allowance,0) + COALESCE(v_emp.additional_savings,0) + v_overtime;

  FOR v_loan IN
    SELECT * FROM staff_loans
    WHERE employee_id = v_employee_id AND status = 'active' AND (principal - amount_repaid) > 0
    ORDER BY disbursed_on
    FOR UPDATE
  LOOP
    v_this := CASE
      WHEN v_loan.repayment_type = 'one_time' THEN v_loan.outstanding
      WHEN v_loan.installment_mode = 'amount' THEN LEAST(v_loan.installment_amount, v_loan.outstanding)
      ELSE LEAST(round(v_loan.principal / v_loan.installment_months, 2), v_loan.outstanding)
    END;
    IF v_this > 0 THEN
      v_loan_ded := v_loan_ded + v_this;
    END IF;
  END LOOP;

  SELECT COALESCE(SUM(amount), 0) INTO v_adj_ded
  FROM staff_deductions
  WHERE employee_id = v_employee_id AND period_month = v_month AND period_year = v_year AND status = 'approved';

  v_other_total := v_manual_other + v_adj_ded;
  v_net := v_gross - v_paye - v_savings - v_pension - v_loan_ded - v_advance - v_other_total;

  INSERT INTO payroll(
    factory_id, employee_id, period_month, period_year,
    basic_salary, housing_allowance, transport_allowance, meal_allowance, medical_allowance, other_allowances,
    hazard_allowance, additional_savings,
    overtime, gross_salary, paye, savings, pension, loans, advance, other_deductions, net_salary,
    payment_method, status, bank_name, account_number, submitted_by, submitted_at
  ) VALUES (
    v_factory, v_employee_id, v_month, v_year,
    v_emp.basic_salary, v_emp.housing_allowance, v_emp.transport_allowance, v_emp.meal_allowance, v_emp.medical_allowance, v_emp.other_allowances,
    COALESCE(v_emp.hazard_allowance,0), COALESCE(v_emp.additional_savings,0),
    v_overtime, v_gross, v_paye, v_savings, v_pension, v_loan_ded, v_advance, v_other_total, v_net,
    v_method, 'pending_approval', v_emp.bank_name, v_emp.account_number, v_uid, now()
  ) RETURNING id INTO v_id;

  FOR v_loan IN
    SELECT * FROM staff_loans
    WHERE employee_id = v_employee_id AND status = 'active' AND (principal - amount_repaid) > 0
    ORDER BY disbursed_on
  LOOP
    v_this := CASE
      WHEN v_loan.repayment_type = 'one_time' THEN v_loan.outstanding
      WHEN v_loan.installment_mode = 'amount' THEN LEAST(v_loan.installment_amount, v_loan.outstanding)
      ELSE LEAST(round(v_loan.principal / v_loan.installment_months, 2), v_loan.outstanding)
    END;
    IF v_this > 0 THEN
      INSERT INTO staff_loan_repayments(loan_id, factory_id, payroll_id, period_month, period_year, amount, status, created_by)
      VALUES (v_loan.id, v_factory, v_id, v_month, v_year, v_this, 'scheduled', v_uid);
    END IF;
  END LOOP;

  UPDATE staff_deductions SET status = 'applied', applied_payroll_id = v_id
  WHERE employee_id = v_employee_id AND period_month = v_month AND period_year = v_year AND status = 'approved';

  PERFORM public.record_workflow_action('payroll', v_id, 'submit', NULL, 'pending_approval', NULL);
  RETURN jsonb_build_object('id', v_id, 'gross_salary', v_gross, 'net_salary', v_net,
                            'loan_deduction', v_loan_ded, 'adjustment_deduction', v_adj_ded,
                            'manual_other_deduction', v_manual_other, 'savings', v_savings);
END; $$;
GRANT EXECUTE ON FUNCTION public.process_payroll(jsonb) TO authenticated;

-- ============ 3. Lugbe's staff ============
DO $$
DECLARE
  v_f uuid := (SELECT id FROM factories WHERE code = 'lugbe');
  r record;
  v_name text;
  v_acct_name text;
  v_added int := 0;
  v_kept text[] := '{}';
BEGIN
  IF v_f IS NULL THEN
    RAISE NOTICE 'No Lugbe Factory -- no staff added';
    RETURN;
  END IF;

  FOR r IN
    SELECT * FROM (VALUES
      -- name, account no, bank, appointed, section, basic, housing, transport, hazard, medical, add. savings, paye, annual savings
      ('JOEL GERSHON',                      '2324132900','UBA',   DATE '2022-01-04','Managers/Officers/Admin Staff',144000,24000,24000,24000,24000,     0,8425,60000),
      ('OSSAI VICTOR OLUCHUKWU',            '2324131288','UBA',   DATE '2023-01-09','Managers/Officers/Admin Staff',132000,22000,22000,22000,22000,     0,5850,60000),
      ('ODUNAYO AKINYELE',                  '2334726944','UBA',   DATE '2025-04-25','Managers/Officers/Admin Staff',138000,23000,23000,23000,23000,     0,6750,10000),
      ('ABBA MURPHY EDWIN',                 '2324371440','UBA',   DATE '2022-04-04','Managers/Officers/Admin Staff',126000,21000,21000,21000,21000,     0,6300,10000),
      ('SUNDAY MICHAEL',                    '2451544748','UBA',   DATE '2022-04-04','Managers/Officers/Admin Staff',120000,20000,20000,20000,20000,     0,4950,10000),
      ('ECHOGA PAUL',                       '2324129593','UBA',   DATE '2022-01-04','Managers/Officers/Admin Staff',108000,18000,18000,18000,18000,     0,2950,15000),
      ('ABASSA BABANGIDA YUSUF',            '2344321858','UBA',   DATE '2025-10-01','Managers/Officers/Admin Staff',132000,22000,22000,22000,22000,     0,6750,10000),
      ('CHINONYE PRUDENCIA AGBAWODIKE',     '4248487243','ZENITH',DATE '2026-07-01','Managers/Officers/Admin Staff',102000,17000,17000,17000,17000,     0,2500,10000),
      ('LIMAN GOSPEL AGBU',                 '2426405171','UBA',   DATE '2026-07-01','Managers/Officers/Admin Staff',102000,17000,17000,17000,17000,     0,2500,10000),
      ('STELLA DAUDA',                      '2427080878','UBA',   DATE '2026-08-06','Managers/Officers/Admin Staff', 90000,15000,15000,15000,15000,     0,1300,10000),
      ('BENSON CHEERS OGBUH',               '2324133550','UBA',   DATE '2022-04-04','Marketers/Drivers',             72000,12000,12000,12000,12000,     0, 900,40000),
      ('USMAN STEPHEN',                     '2324234598','UBA',   DATE '2022-09-12','Marketers/Drivers',             54000, 9000, 9000, 9000, 9000,     0, 500,10000),
      ('AMEH SAMUEL OJONUGWA',              '2324233807','UBA',   DATE '2022-11-07','Marketers/Drivers',             96000,16000,16000,16000,16000,     0,1600,35000),
      ('KALU OBINNA',                       '2324232800','UBA',   DATE '2022-10-24','Marketers/Drivers',             54000, 9000, 9000, 9000, 9000,     0, 500,30000),
      ('MICHA SUCCESS',                     '2102000977','UBA',   DATE '2025-12-22','Marketers/Drivers',             81000,13500,13500,13500,13500,     0,1300,30000),
      ('DANIEL EZRA SULEIMAN',              '2324339431','UBA',   DATE '2023-03-13','Marketers/Drivers',             48000, 8000, 8000, 8000, 8000,     0,   0,10000),
      ('SESAN ADEYELE',                     '4322620915','ZENITH',DATE '2025-05-02','Blowing Unit',                  90000,15000,15000,15000,15000,     0,1600,10000),
      ('EGWA PETER EFEKE',                  '2324223707','UBA',   DATE '2024-01-08','Blowing Unit',                  54000, 9000, 9000, 9000, 9000,     0, 500, 5000),
      ('WISDOM YUSUF',                      '2324352209','UBA',   DATE '2022-11-01','Blowing Unit',                  54000, 9000, 9000, 9000, 9000,     0,   0, 5000),
      ('BULUS CLEMENT MAGAJI',              '2103221366','UBA',   DATE '2026-03-23','Blowing Unit',                  48000, 8000, 8000, 8000, 8000,     0,   0, 5000),
      ('SAMUEL AJIKE UKOHA',                '2417632658','UBA',   DATE '2026-04-22','Blowing Unit',                  84000,14000,14000,14000,14000,     0,1300,10000),
      ('ALHERI MABUR',                      '2392588083','UBA',   DATE '2025-12-22','Production Staff',              60000,10000,10000,10000,10000,     0, 500, 5000),
      ('EZE ONYEKACHI PAUL',                '2324232336','UBA',   DATE '2024-01-09','Production Staff',              51000, 8500, 8500, 8500, 8500,     0,   0, 5000),
      ('HENRY AGBONIKA',                    '2329193399','UBA',   DATE '2024-09-10','Production Staff',              51000, 8500, 8500, 8500, 8500,     0,   0, 5000),
      ('MSUGH DENNIS ORSEER',               '2349912521','UBA',   DATE '2024-10-14','Production Staff',              54000, 9000, 9000, 9000, 9000,     0, 500, 5000),
      ('DOGARA MOSES',                      '2220454920','UBA',   DATE '2024-10-14','Production Staff',              54000, 9000, 9000, 9000, 9000,     0, 500, 5000),
      ('ROSE SIMON',                        '2353997709','UBA',   DATE '2025-01-09','Production Staff',              48000, 8000, 8000, 8000, 8000,     0,   0, 5000),
      ('SAMUEL EBAK GODSTIME',              '2365506571','UBA',   DATE '2025-05-19','Production Staff',              48000, 8000, 8000, 8000, 8000,     0,   0, 5000),
      ('CHALBYEN OLIVER BANDA',             '2312194400','UBA',   DATE '2026-01-03','Production Staff',              48000, 8000, 8000, 8000, 8000,100000,   0,    0),
      ('JERRY AMEH LAWANI',                 '2418006238','UBA',   DATE '2026-02-26','Production Staff',              48000, 8000, 8000, 8000, 8000,     0,   0, 5000),
      ('ANDREW DINDAH DAVID',               '2400506876','UBA',   DATE '2026-03-23','Production Staff',              48000, 8000, 8000, 8000, 8000,     0,   0, 5000),
      ('MERCY MAKWIN STEPHEN',              '4322702066','ZENITH',DATE '2026-04-07','Production Staff',              48000, 8000, 8000, 8000, 8000,     0,   0, 5000),
      ('NASAK NENMELL AMOS',                '2418860634','UBA',   DATE '2026-05-01','Production Staff',              48000, 8000, 8000, 8000, 8000,     0,   0, 5000),
      ('DOMNICA ASHEOJUMA',                 '2437956286','ZENITH',DATE '2026-05-02','Production Staff',              48000, 8000, 8000, 8000, 8000,     0,   0, 5000),
      ('ACHI REJOICE',                      '2235854931','UBA',   DATE '2026-05-14','Production Staff',              48000, 8000, 8000, 8000, 8000,     0,   0, 5000),
      ('ZAKKA KEFAS WARDAH',                '2109493587','UBA',   DATE '2026-05-14','Production Staff',              48000, 8000, 8000, 8000, 8000,     0,   0, 5000),
      ('JOSEPH PROMISE (Oluwaseyi David)',  '2312264691','UBA',   DATE '2026-09-07','Production Staff',              48000, 8000, 8000, 8000, 8000,     0,   0, 5000),
      ('JOSHUA CHUKWU (Juliet Eze)',        '2399880463','UBA',   DATE '2026-09-07','Production Staff',              48000, 8000, 8000, 8000, 8000, 10000,   0,    0),
      ('JENNIFER DAUDA',                    '2308048625','UBA',   DATE '2026-09-07','Production Staff',              48000, 8000, 8000, 8000, 8000,     0,   0, 5000),
      ('FAVOUR VONGCHIR FRIDAY (Emmanuel Ogb)','2267986446','UBA',DATE '2026-09-07','Production Staff',              48000, 8000, 8000, 8000, 8000,     0,   0, 5000),
      ('ADA MARY ADEJOR',                   '2458266090','UBA',   DATE '2026-10-08','Production Staff',              48000, 8000, 8000, 8000, 8000,     0,   0, 5000),
      ('CHUKWURAH BLESSING (Chalbyen Oliver)','2312194400','UBA', DATE '2025-10-07','Production Staff (Sachet)',      82744.67,0,  0,    0,    0,     0,   0, 5000),
      ('PATIENCE YAKUBU AGNES',             '2308111109','UBA',   DATE '2025-10-10','Production Staff (Sachet)',      82744.67,0,  0,    0,    0,     0,   0, 5000),
      ('LUBEM EPHRAIM IORZAAN',             '2354762735','UBA',   DATE '2026-02-25','Production Staff (Sachet)',      82744.67,0,  0,    0,    0,     0,   0, 5000),
      ('NKANU PETER OKORO',                 '2324234983','UBA',   DATE '2022-11-01','Drivers',                       66000,11000,11000,11000,11000,     0,   0,10000),
      ('ABRAHAM MOSES',                     '2095599883','UBA',   DATE '2025-12-08','Drivers',                       72000,12000,12000,12000,12000,     0,1000, 5000),
      ('MICHAEL ANDEM OKO',                 '2392597698','UBA',   DATE '2025-05-19','Drivers',                       51000, 8500, 8500, 8500, 8500,     0,   0, 5000),
      ('KOR CHRISTOPHER KARSHIMA',          '2167680789','UBA',   DATE '2026-09-14','Drivers',                       66000,11000,11000,11000,11000,     0,1000, 5000),
      ('SUNDAY ABU',                        '2458264027','UBA',   DATE '2026-10-14','Drivers',                       60000,10000,10000,10000,10000,     0,1000, 5000),
      ('OBADIARU EMMANUEL',                 '2392606725','UBA',   DATE '2026-01-19','Motor Boys',                    75000,12500,12500,12500,12500,     0,1200,10000),
      ('DAVID BARTHOLOMEW',                 '2349911830','UBA',   DATE '2024-09-09','Motor Boys',                    48000, 8000, 8000, 8000, 8000,     0,   0,20000),
      ('DAVID CHIBUIKE ALOKA',              '2438241039','ZENITH',DATE '2026-01-05','Motor Boys',                    48000, 8000, 8000, 8000, 8000,100000,   0,    0),
      ('SUGHNEN ISAIAH DANIEL',             '2391110285','UBA',   DATE '2026-01-07','Motor Boys',                    48000, 8000, 8000, 8000, 8000,     0,   0, 5000),
      ('KWA ESTHER',                        '2356406499','UBA',   DATE '2025-02-03','Cleaners',                      48000, 8000, 8000, 8000, 8000,     0,   0,20000),
      ('SHEBA FIDELIS',                     '2356404945','UBA',   DATE '2025-01-09','Cleaners',                      48000, 8000, 8000, 8000, 8000,     0,   0, 5000),
      ('EMMANUEL ELAIGWU',                  '2328145638','UBA',   DATE '2026-08-01','Cleaners',                      48000, 8000, 8000, 8000, 8000,     0,   0, 5000),
      ('CHIEMERE COLLINS NWAKAEZE',         '2196112549','UBA',   DATE '2026-08-01','Cleaners',                      48000, 8000, 8000, 8000, 8000,     0,   0, 5000),
      ('JOHN CLEMENTINA NAANSHEN',          '2451550242','UBA',   DATE '2026-09-07','Cleaners',                      48000, 8000, 8000, 8000, 8000,     0,   0, 5000),
      ('NANDES ALHERI',                     '2451535999','UBA',   DATE '2026-09-07','Cleaners',                      48000, 8000, 8000, 8000, 8000,     0,   0, 5000)
    ) AS t(sheet_name, acct, bank, appointed, section, basic, housing, transport, hazard, medical, add_sav, paye, savings)
  LOOP
    -- "NAME (Account Holder)": the staff member, paid into another's account.
    v_name := btrim(regexp_replace(r.sheet_name, '\s*\(.*\)\s*$', ''));
    v_acct_name := NULLIF(btrim(substring(r.sheet_name FROM '\(([^)]*)\)')), '');
    v_name := regexp_replace(v_name, '\s+', ' ', 'g');

    IF EXISTS (SELECT 1 FROM employees WHERE factory_id = v_f
                 AND lower(regexp_replace(full_name, '[^A-Za-z]', '', 'g'))
                     = lower(regexp_replace(v_name, '[^A-Za-z]', '', 'g'))) THEN
      v_kept := v_kept || v_name;
      CONTINUE;
    END IF;

    INSERT INTO employees(factory_id, full_name, department, employment_date, status,
                          basic_salary, housing_allowance, transport_allowance, hazard_allowance,
                          medical_allowance, additional_savings, paye_monthly, savings_deduction,
                          bank_name, account_number, account_name)
    VALUES (v_f, initcap(v_name), r.section, r.appointed, 'active',
            r.basic, r.housing, r.transport, r.hazard, r.medical, r.add_sav, r.paye, r.savings,
            r.bank, r.acct, v_acct_name);
    v_added := v_added + 1;
  END LOOP;

  INSERT INTO audit_logs(user_id, factory_id, action, entity, entity_id, new_value)
  VALUES (auth.uid(), v_f, 'import', 'employees', 'LUGBE-STAFF-NOV-2026',
          jsonb_build_object('added', v_added, 'already_there', to_jsonb(v_kept),
                             'source', 'Elim Staff Salary To Bank For November 2026'));
  RAISE NOTICE 'Lugbe staff: % added; already there (left as they are): %', v_added,
    COALESCE(array_to_string(v_kept, ', '), 'none');
END $$;
