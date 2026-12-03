-- ============================================================================
-- Lugbe: expenses an accountant records are posted at once (3 Dec 2026)
-- ----------------------------------------------------------------------------
-- User (2026-12-03), on Account/Finance › All activity in Lugbe (three
-- "Security" expenses of 3 Dec -- Incentive for Head of Security 15,000,
-- Incentive for Sunday Ujah 10,000, Incentive for Security 10,000 -- shown
-- "Pending Approval"): "accountant logs this and nobody approves it, remove
-- the pending and let it be posted".
--   1. From now on an expense recorded in Lugbe by an accountant is posted
--      the moment it is saved (approved by the accountant who recorded it).
--   2. Lugbe expenses already waiting that an accountant recorded are posted
--      now, each with a workflow 'post' step and an audit entry.
-- Expenses recorded by anyone else still wait for approval. Kubwa is not
-- read or changed. Safe to run again.
-- ============================================================================

CREATE OR REPLACE FUNCTION public._lugbe_accountant_expense_posts()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE
  v_uid uuid := COALESCE(NEW.submitted_by, NEW.recorded_by, auth.uid());
BEGIN
  IF v_uid IS NOT NULL
     AND NEW.status::text = 'pending_approval'
     AND NEW.factory_id = (SELECT id FROM factories WHERE code = 'lugbe')
     AND public.has_role(v_uid, 'accountant') THEN
    NEW.status := 'posted';
    NEW.approval_status := 'approved';
    NEW.approved_by := (SELECT COALESCE(full_name, email, 'Accountant') FROM profiles WHERE id = v_uid);
    NEW.approved_at := now();
    NEW.reviewed_by := v_uid;
    NEW.reviewed_at := now();
  END IF;
  RETURN NEW;
END;
$$;
DROP TRIGGER IF EXISTS trg_lugbe_accountant_expense_posts ON public.expenses;
CREATE TRIGGER trg_lugbe_accountant_expense_posts BEFORE INSERT ON public.expenses
  FOR EACH ROW EXECUTE FUNCTION public._lugbe_accountant_expense_posts();

DO $$
DECLARE
  v_f uuid := (SELECT id FROM factories WHERE code = 'lugbe');
  e record;
  v_name text;
  v_n int := 0;
BEGIN
  IF v_f IS NULL THEN
    RAISE NOTICE 'Lugbe Factory not found -- nothing changed';
    RETURN;
  END IF;
  FOR e IN
    SELECT x.* FROM expenses x
     WHERE x.factory_id = v_f AND x.status::text = 'pending_approval'
       AND public.has_role(COALESCE(x.submitted_by, x.recorded_by), 'accountant')
     FOR UPDATE
  LOOP
    v_name := (SELECT COALESCE(full_name, email, 'Accountant') FROM profiles
                WHERE id = COALESCE(e.submitted_by, e.recorded_by));
    UPDATE expenses SET status = 'posted', approval_status = 'approved', approved_by = v_name,
           approved_at = now(), reviewed_by = COALESCE(e.submitted_by, e.recorded_by), reviewed_at = now()
     WHERE id = e.id;
    INSERT INTO workflow_approval_history (module, entity_id, transaction_type, action, actor, from_status, to_status, comment)
    VALUES ('expenses', e.id, 'expense_approval', 'post', COALESCE(e.submitted_by, e.recorded_by),
            'pending_approval', 'posted', 'Accountant''s expense posted without approval (user, 3 Dec 2026)');
    INSERT INTO audit_logs (user_id, factory_id, action, entity, entity_id, old_value, new_value)
    VALUES (auth.uid(), v_f, 'post_expense', 'expenses', e.id::text,
            jsonb_build_object('status', e.status, 'amount', e.amount, 'description', e.description),
            jsonb_build_object('status', 'posted', 'reason', 'Accountant''s expense posted without approval (user, 3 Dec 2026)'));
    RAISE NOTICE 'POSTED % -- % (%)', e.expense_date, e.description, e.amount;
    v_n := v_n + 1;
  END LOOP;
  RAISE NOTICE '% Lugbe accountant expense(s) posted', v_n;
END $$;
