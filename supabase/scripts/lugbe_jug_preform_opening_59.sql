-- Lugbe: clear the test JUG PREFORM figures and set Liman Gospel's opening
-- stock to 59 pieces (user, 2026-12-18: "they are all test not a real figure").
-- Run AFTER 20261218110000_lugbe_qc_jug_preform_opening.sql. Runs ONCE only, so
-- it can never undo real entries made later.
--   * jug blowing records so far are reversed;
--   * jug preforms QC has ACCEPTED from the Store are reversed, back into the
--     Store's stock. An issue still waiting for QC is left alone;
--   * opening stock: 59 for Liman Gospel, nothing for anyone else.
-- Nothing is deleted: rows are marked 'reversed' and each step is audit-logged.
DO $$
DECLARE
  v_factory uuid := (SELECT id FROM factories WHERE code = 'lugbe');
  v_why constant text := 'Test data cleared (jug preform, 18 Dec 2026)';
  v_date date := date_trunc('month', now() AT TIME ZONE 'Africa/Lagos')::date - 1;
  v_material uuid;
  v_operator uuid;
  r record;
BEGIN
  IF EXISTS (SELECT 1 FROM audit_logs WHERE action = 'clear_lugbe_jug_preform_test') THEN
    RAISE EXCEPTION 'This script has already been run -- nothing changed';
  END IF;
  SELECT id INTO STRICT v_material FROM raw_materials
   WHERE factory_id = v_factory AND upper(btrim(name)) = 'JUG PREFORM';
  SELECT id INTO STRICT v_operator FROM profiles p
   WHERE p.full_name ILIKE '%liman%' AND p.full_name ILIKE '%gospel%';

  -- Blowing records, newest first.
  FOR r IN SELECT * FROM preform_shift_records
            WHERE material_id = v_material AND status <> 'reversed'
            ORDER BY submitted_at DESC NULLS FIRST, created_at DESC LOOP
    IF r.status <> 'draft' THEN PERFORM public._pf_undo_usage(r.id, v_why); END IF;
    UPDATE preform_shift_records SET status = 'reversed', reversed_at = now(), reversal_reason = v_why, updated_at = now()
     WHERE id = r.id;
    PERFORM public._pf_audit(v_factory, 'reverse_preform_shift', 'preform_shift_records', r.id, NULL,
                             jsonb_build_object('reason', v_why));
  END LOOP;

  -- Accepted Store issues: the pieces go back into the Store.
  FOR r IN SELECT * FROM preform_issues WHERE material_id = v_material AND status = 'accepted'
            ORDER BY issued_at DESC LOOP
    PERFORM public._pf_move(r.factory_id, r.operator_id, r.material_id, 'issue_reversed', -r.pieces, r.issue_date,
                            r.reference, r.id, NULL, v_why);
    PERFORM public._pf_store_back(r.material_id, r.pieces, r.unit_cost, r.reference, v_why);
    UPDATE preform_issues SET status = 'reversed', shift_record_id = NULL, reversed_at = now(), reversal_reason = v_why
     WHERE id = r.id;
    PERFORM public._pf_audit(v_factory, 'reverse_preform_issue', 'preform_issues', r.id, NULL,
                             jsonb_build_object('reason', v_why, 'pieces_back_to_store', r.pieces));
  END LOOP;

  -- Opening stock: 59 for Liman Gospel, 0 for anyone else.
  FOR r IN
    SELECT o.id AS operator_id,
           (CASE WHEN o.id = v_operator THEN 59 ELSE 0 END)
             - COALESCE((SELECT SUM(x.quantity) FROM preform_movements x
                          WHERE x.operator_id = o.id AND x.material_id = v_material
                            AND x.movement_type = 'opening_stock'), 0) AS delta
      FROM (SELECT v_operator AS id
            UNION SELECT operator_id FROM preform_movements WHERE material_id = v_material) o
  LOOP
    PERFORM public._pf_move(v_factory, r.operator_id, v_material, 'opening_stock', r.delta, v_date,
                            NULL, NULL, NULL, 'Opening stock');
  END LOOP;

  -- A holding with no ledger lines behind it is a test figure too.
  UPDATE preform_holdings h SET updated_at = now(),
         quantity = COALESCE((SELECT SUM(x.quantity) FROM preform_movements x
                               WHERE x.operator_id = h.operator_id AND x.material_id = h.material_id), 0)
   WHERE h.material_id = v_material;

  PERFORM public._pf_audit(v_factory, 'clear_lugbe_jug_preform_test', 'raw_materials', v_material, NULL,
                           jsonb_build_object('operator_id', v_operator, 'opening', 59));
END $$;

-- Check: Liman Gospel should hold 59.
SELECT p.full_name, h.quantity AS held,
       (SELECT COUNT(*) FROM preform_issues i WHERE i.operator_id = h.operator_id AND i.material_id = h.material_id
          AND i.status = 'issued') AS store_issues_waiting
  FROM preform_holdings h
  JOIN raw_materials m ON m.id = h.material_id
  JOIN profiles p ON p.id = h.operator_id
 WHERE upper(btrim(m.name)) = 'JUG PREFORM';
