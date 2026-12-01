-- Run as the database owner on an empty development database with all migrations applied.
BEGIN;

INSERT INTO auth.users (id, email, raw_user_meta_data) VALUES
  ('60000000-0000-0000-0000-000000000001', 'review-admin@example.test', '{"full_name":"Review Admin"}'),
  ('60000000-0000-0000-0000-000000000002', 'review-first-manager@example.test', '{"full_name":"First Reviewer"}'),
  ('60000000-0000-0000-0000-000000000003', 'review-second-manager@example.test', '{"full_name":"Second Reviewer"}'),
  ('60000000-0000-0000-0000-000000000004', 'review-owner@example.test', '{"full_name":"First Employee"}'),
  ('60000000-0000-0000-0000-000000000005', 'review-other-owner@example.test', '{"full_name":"Second Employee"}'),
  ('60000000-0000-0000-0000-000000000006', 'review-alt-admin@example.test', '{"full_name":"Second Admin"}');

UPDATE public.profiles SET role = 'admin' WHERE id IN (
  '60000000-0000-0000-0000-000000000001', '60000000-0000-0000-0000-000000000006'
);
UPDATE public.profiles SET role = 'manager' WHERE id IN (
  '60000000-0000-0000-0000-000000000002', '60000000-0000-0000-0000-000000000003'
);
DO $$
DECLARE
  admin_id constant uuid := '60000000-0000-0000-0000-000000000001';
  alt_admin_id constant uuid := '60000000-0000-0000-0000-000000000006';
  manager_id constant uuid := '60000000-0000-0000-0000-000000000002';
  other_manager_id constant uuid := '60000000-0000-0000-0000-000000000003';
  owner_id constant uuid := '60000000-0000-0000-0000-000000000004';
  other_owner_id constant uuid := '60000000-0000-0000-0000-000000000005';
  rejected_id constant uuid := '70000000-0000-0000-0000-000000000001';
  other_rejected_id constant uuid := '70000000-0000-0000-0000-000000000002';
  pending_id constant uuid := '70000000-0000-0000-0000-000000000003';
  approved_id constant uuid := '70000000-0000-0000-0000-000000000004';
  admin_expense_id constant uuid := '70000000-0000-0000-0000-000000000005';
  manager_expense_id constant uuid := '70000000-0000-0000-0000-000000000006';
  manager_receipt_id uuid;
  result jsonb;
  entry jsonb;
BEGIN
  ASSERT NOT has_table_privilege('authenticated', 'private.expense_review_requests', 'SELECT');
  ASSERT NOT has_function_privilege('authenticated', 'public.rems_expense_review_queue(uuid,integer,integer)', 'EXECUTE');
  ASSERT NOT has_function_privilege('anon', 'public.rems_request_expense_review(uuid,uuid,text)', 'EXECUTE');
  ASSERT NOT has_function_privilege('authenticated', 'public.rems_decide_expense_review(uuid,uuid,text,text)', 'EXECUTE');
  ASSERT has_function_privilege('service_role', 'public.rems_decide_expense_review(uuid,uuid,text,text)', 'EXECUTE');
  ASSERT has_function_privilege('service_role', 'public.rems_expense_review_queue(uuid,integer,integer)', 'EXECUTE');
  ASSERT NOT has_function_privilege('authenticated', 'public.rems_reviewable_expense(uuid,uuid)', 'EXECUTE');
  ASSERT NOT has_function_privilege('authenticated', 'public.rems_reviewable_receipt(uuid,uuid)', 'EXECUTE');
  ASSERT has_function_privilege('service_role', 'public.rems_reviewable_receipt(uuid,uuid)', 'EXECUTE');

  PERFORM public.rems_submit_expense(owner_id, rejected_id, 25.05, 'USD', 'Meals', current_date, 'Expense one', NULL);
  PERFORM public.rems_submit_expense(other_owner_id, other_rejected_id, 32.10, 'USD', 'Equipment', current_date, 'Expense two', NULL);
  PERFORM public.rems_submit_expense(owner_id, pending_id, 10.00, 'USD', 'Meals', current_date, 'Pending expense', NULL);
  PERFORM public.rems_submit_expense(owner_id, approved_id, 50.00, 'USD', 'Travel', current_date, 'Approved expense', NULL);
  ASSERT (SELECT assigned_manager_id IS NULL FROM public.expenses WHERE id = rejected_id);
  -- A record from before shared queues may still have a specific reviewer.
  UPDATE public.expenses SET assigned_manager_id = manager_id WHERE id = rejected_id;
  ASSERT public.rems_reviewable_expense(other_manager_id, rejected_id)->>'id' = rejected_id::text;
  PERFORM public.rems_review_expense(manager_id, rejected_id, 'rejected', 'Business purpose was missing.');
  PERFORM public.rems_review_expense(other_manager_id, other_rejected_id, 'rejected', 'Missing documentation.');
  PERFORM public.rems_review_expense(manager_id, approved_id, 'approved', NULL);

  BEGIN
    PERFORM public.rems_request_expense_review(other_owner_id, rejected_id, 'Someone else''s expense');
    RAISE EXCEPTION 'A different employee could request a review';
  EXCEPTION WHEN SQLSTATE 'PT404' THEN NULL;
  END;
  BEGIN
    PERFORM public.rems_request_expense_review(owner_id, pending_id, 'Pending expense');
    RAISE EXCEPTION 'A pending expense was eligible';
  EXCEPTION WHEN SQLSTATE 'PT409' THEN NULL;
  END;
  BEGIN
    PERFORM public.rems_request_expense_review(owner_id, approved_id, 'Approved expense');
    RAISE EXCEPTION 'An approved expense was eligible';
  EXCEPTION WHEN SQLSTATE 'PT409' THEN NULL;
  END;
  BEGIN
    PERFORM public.rems_request_expense_review(owner_id, rejected_id, E' \t\n');
    RAISE EXCEPTION 'A blank reason was accepted';
  EXCEPTION WHEN SQLSTATE 'PT422' THEN NULL;
  END;

  result := public.rems_request_expense_review(owner_id, rejected_id, '  This meal was part of the client visit.  ');
  ASSERT result->>'expense_id' = rejected_id::text AND result->>'created_at' IS NOT NULL;
  ASSERT result->>'reason' = 'This meal was part of the client visit.';
  BEGIN
    PERFORM public.rems_request_expense_review(owner_id, rejected_id, 'A duplicate request');
    RAISE EXCEPTION 'A second review could be requested for the same expense';
  EXCEPTION WHEN SQLSTATE 'PT409' THEN NULL;
  END;
  ASSERT (SELECT status FROM public.expenses WHERE id = rejected_id) = 'rejected';
  ASSERT (SELECT count(*) FROM public.audit_logs WHERE expense_id = rejected_id AND action = 'expense_review_requested') = 1;
  PERFORM public.rems_request_expense_review(other_owner_id, other_rejected_id, 'The documentation was on file.');

  result := public.rems_employee_expense_history(owner_id);
  ASSERT jsonb_array_length(result->'expenses') = 3;
  SELECT item INTO entry FROM jsonb_array_elements(result->'expenses') AS item WHERE item->>'id' = rejected_id::text;
  ASSERT entry#>>'{review_request,reason}' = 'This meal was part of the client visit.';
  ASSERT entry->>'rejection_reason' = 'Business purpose was missing.';
  ASSERT strpos(result::text, 'The documentation was on file.') = 0;

  result := public.rems_expense_review_queue(manager_id, 0, 25);
  ASSERT result->>'total' = '2';
  SELECT item INTO entry FROM jsonb_array_elements(result->'review_requests') AS item
    WHERE item->>'expense_id' = rejected_id::text;
  ASSERT entry->>'can_decide' = 'true';
  ASSERT entry->>'rejection_reason' = 'Business purpose was missing.';
  ASSERT entry->>'employee_name' = 'First Employee';
  result := public.rems_expense_review_queue(other_manager_id, 0, 25);
  ASSERT result->>'total' = '2';
  result := public.rems_expense_review_queue(admin_id, 1, 1);
  ASSERT result->>'total' = '2' AND jsonb_array_length(result->'review_requests') = 1;
  BEGIN
    PERFORM public.rems_expense_review_queue(owner_id, 0, 25);
    RAISE EXCEPTION 'An employee used the reviewer queue';
  EXCEPTION WHEN SQLSTATE 'PT403' THEN NULL;
  END;

  result := public.rems_admin_expense_audit_history(admin_id, rejected_id, 0, 25);
  ASSERT EXISTS (SELECT 1 FROM jsonb_array_elements(result->'events') AS item
    WHERE item->>'action' = 'expense_review_requested' AND item->>'actor_id' = owner_id::text);
  ASSERT strpos(result::text, 'This meal was part of the client visit.') = 0;

  BEGIN
    PERFORM public.rems_decide_expense_review(owner_id, rejected_id, 'approved', NULL);
    RAISE EXCEPTION 'An employee decided a review';
  EXCEPTION WHEN SQLSTATE 'PT403' THEN NULL;
  END;
  BEGIN
    PERFORM public.rems_decide_expense_review(manager_id, approved_id, 'approved', NULL);
    RAISE EXCEPTION 'An expense without a review could be decided';
  EXCEPTION WHEN SQLSTATE 'PT404' THEN NULL;
  END;
  BEGIN
    PERFORM public.rems_decide_expense_review(other_manager_id, other_rejected_id, 'denied', ' ');
    RAISE EXCEPTION 'A denial without a reason was accepted';
  EXCEPTION WHEN SQLSTATE 'PT422' THEN NULL;
  END;

  result := public.rems_decide_expense_review(other_manager_id, rejected_id, 'approved', '  Business purpose confirmed.  ');
  ASSERT result->>'expense_status' = 'approved' AND result->>'decision_reason' = 'Business purpose confirmed.';
  ASSERT (SELECT status FROM public.expenses WHERE id = rejected_id) = 'approved';
  ASSERT (SELECT count(*) FROM public.approvals WHERE expense_id = rejected_id) = 2;
  ASSERT EXISTS (SELECT 1 FROM public.approvals WHERE expense_id = rejected_id AND decision = 'rejected');
  ASSERT EXISTS (SELECT 1 FROM public.approvals WHERE expense_id = rejected_id AND decision = 'approved'
    AND reviewer_id = other_manager_id);
  BEGIN
    PERFORM public.rems_decide_expense_review(manager_id, rejected_id, 'approved', NULL);
    RAISE EXCEPTION 'A closed review could be decided twice';
  EXCEPTION WHEN SQLSTATE 'PT409' THEN
    ASSERT SQLERRM = 'This review request has already been decided.';
  END;
  result := public.rems_expense_review_queue(manager_id, 0, 25);
  ASSERT result->>'total' = '2';
  SELECT item INTO entry FROM jsonb_array_elements(result->'review_requests') AS item
    WHERE item->>'expense_id' = rejected_id::text;
  ASSERT entry->>'can_decide' = 'false';
  ASSERT entry->>'decision' = 'approved';
  ASSERT entry->>'decided_by_name' = 'Second Reviewer';
  result := public.rems_employee_expense_history(owner_id);
  SELECT item INTO entry FROM jsonb_array_elements(result->'expenses') AS item WHERE item->>'id' = rejected_id::text;
  ASSERT entry->>'status' = 'approved' AND entry#>>'{review_request,decision}' = 'approved';
  ASSERT entry->>'rejection_reason' = 'Business purpose was missing.';
  ASSERT entry#>>'{review_request,decision_reason}' = 'Business purpose confirmed.';

  result := public.rems_decide_expense_review(admin_id, other_rejected_id, 'denied', 'Documentation is still missing.');
  ASSERT result->>'expense_status' = 'rejected' AND result->>'decision' = 'denied';
  ASSERT (SELECT status FROM public.expenses WHERE id = other_rejected_id) = 'rejected';
  ASSERT (SELECT count(*) FROM public.approvals WHERE expense_id = other_rejected_id) = 1;
  result := public.rems_employee_expense_history(other_owner_id);
  ASSERT result#>>'{expenses,0,review_request,decision}' = 'denied';
  ASSERT result#>>'{expenses,0,review_request,decision_reason}' = 'Documentation is still missing.';
  ASSERT result#>>'{expenses,0,rejection_reason}' = 'Missing documentation.';
  result := public.rems_admin_expense_audit_history(admin_id, other_rejected_id, 0, 25);
  ASSERT EXISTS (SELECT 1 FROM jsonb_array_elements(result->'events') AS item
    WHERE item->>'action' = 'expense_review_denied' AND item->>'actor_id' = admin_id::text);
  ASSERT strpos(result::text, 'Documentation is still missing.') = 0;
  result := public.rems_admin_expense_audit_history(admin_id, rejected_id, 0, 25);
  ASSERT EXISTS (SELECT 1 FROM jsonb_array_elements(result->'events') AS item
    WHERE item->>'action' = 'expense_review_approved' AND item->>'actor_id' = other_manager_id::text);
  result := public.rems_admin_spending_report(admin_id, current_date, current_date);
  ASSERT result#>>'{totals,0,approved_amount}' = '75.05';

  PERFORM public.rems_submit_expense(manager_id, manager_expense_id, 20, 'USD', 'Meals', current_date, 'Manager expense',
    '{"storage_path":"role-test/manager.pdf","original_name":"manager.pdf","content_type":"application/pdf","size_bytes":10}');
  ASSERT (SELECT assigned_manager_id IS NULL FROM public.expenses WHERE id = manager_expense_id);
  UPDATE public.expenses SET assigned_manager_id = other_manager_id WHERE id = manager_expense_id;
  SELECT id INTO manager_receipt_id FROM public.receipts WHERE expense_id = manager_expense_id;
  BEGIN
    PERFORM public.rems_review_expense(other_manager_id, manager_expense_id, 'approved', NULL);
    RAISE EXCEPTION 'A manager could approve a peer expense';
  EXCEPTION WHEN SQLSTATE 'PT403' THEN NULL;
  END;
  BEGIN
    PERFORM public.rems_reviewable_receipt(other_manager_id, manager_receipt_id);
    RAISE EXCEPTION 'A manager could read a peer receipt';
  EXCEPTION WHEN SQLSTATE 'PT404' THEN NULL;
  END;
  ASSERT public.rems_reviewable_receipt(alt_admin_id, manager_receipt_id)->>'storage_path' = 'role-test/manager.pdf';
  -- The old API could leave a decision row behind before updating a pending expense.
  INSERT INTO public.approvals (expense_id, reviewer_id, decision)
  VALUES (manager_expense_id, other_manager_id, 'approved');
  PERFORM public.rems_review_expense(admin_id, manager_expense_id, 'rejected', 'Please clarify.');
  ASSERT EXISTS (SELECT 1 FROM public.approvals WHERE expense_id = manager_expense_id AND reviewer_id = other_manager_id);
  PERFORM public.rems_request_expense_review(manager_id, manager_expense_id, 'Clarification for the reviewer.');
  BEGIN
    PERFORM public.rems_decide_expense_review(other_manager_id, manager_expense_id, 'approved', NULL);
    RAISE EXCEPTION 'A manager could decide a peer review request';
  EXCEPTION WHEN SQLSTATE 'PT403' THEN NULL;
  END;
  ASSERT public.rems_expense_review_queue(other_manager_id, 0, 25)->>'total' = '2';
  ASSERT public.rems_expense_review_queue(alt_admin_id, 0, 25)->>'total' = '3';
  ASSERT public.rems_decide_expense_review(alt_admin_id, manager_expense_id, 'approved', NULL)->>'expense_status' = 'approved';

  PERFORM public.rems_submit_expense(admin_id, admin_expense_id, 14, 'USD', 'Meals', current_date, 'Admin expense', NULL);
  PERFORM public.rems_review_expense(alt_admin_id, admin_expense_id, 'rejected', 'Please clarify.');
  PERFORM public.rems_request_expense_review(admin_id, admin_expense_id, 'Clarification for the reviewer.');
  BEGIN
    PERFORM public.rems_decide_expense_review(admin_id, admin_expense_id, 'approved', NULL);
    RAISE EXCEPTION 'An administrator could review their own expense';
  EXCEPTION WHEN SQLSTATE 'PT403' THEN NULL;
  END;
  result := public.rems_expense_review_queue(admin_id, 0, 25);
  ASSERT NOT EXISTS (SELECT 1 FROM jsonb_array_elements(result->'review_requests') AS item
    WHERE item->>'expense_id' = admin_expense_id::text);
END;
$$;

SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claim.sub', '60000000-0000-0000-0000-000000000003', true);
DO $$
BEGIN
  ASSERT EXISTS (SELECT 1 FROM public.expenses WHERE id = '70000000-0000-0000-0000-000000000001');
  ASSERT NOT EXISTS (SELECT 1 FROM public.expenses WHERE id = '70000000-0000-0000-0000-000000000006');
  ASSERT NOT EXISTS (SELECT 1 FROM public.receipts WHERE storage_path = 'role-test/manager.pdf');
END;
$$;
RESET ROLE;

ALTER TABLE public.audit_logs ADD CONSTRAINT test_review_audit_failure
CHECK (action <> 'expense_review_requested' OR expense_id <> '70000000-0000-0000-0000-000000000003');

DO $$
DECLARE
  pending_id constant uuid := '70000000-0000-0000-0000-000000000003';
BEGIN
  PERFORM public.rems_review_expense('60000000-0000-0000-0000-000000000002', pending_id, 'rejected', 'Policy question.');
  BEGIN
    PERFORM public.rems_request_expense_review('60000000-0000-0000-0000-000000000004', pending_id, 'Please reconsider.');
    RAISE EXCEPTION 'A review request was written despite its audit failure';
  EXCEPTION WHEN check_violation THEN NULL;
  END;
  ASSERT NOT EXISTS (SELECT 1 FROM private.expense_review_requests WHERE expense_id = pending_id);
END;
$$;

ALTER TABLE public.audit_logs DROP CONSTRAINT test_review_audit_failure;
ALTER TABLE public.audit_logs ADD CONSTRAINT test_review_decision_audit_failure
CHECK (action <> 'expense_review_approved' OR expense_id <> '70000000-0000-0000-0000-000000000003');

DO $$
DECLARE
  tested_id constant uuid := '70000000-0000-0000-0000-000000000003';
BEGIN
  PERFORM public.rems_request_expense_review('60000000-0000-0000-0000-000000000004', tested_id, 'Please reconsider.');
  BEGIN
    PERFORM public.rems_decide_expense_review('60000000-0000-0000-0000-000000000002', tested_id, 'approved', NULL);
    RAISE EXCEPTION 'A review decision was saved despite its audit failure';
  EXCEPTION WHEN check_violation THEN NULL;
  END;
  ASSERT (SELECT status FROM public.expenses WHERE id = tested_id) = 'rejected';
  ASSERT EXISTS (SELECT 1 FROM private.expense_review_requests WHERE expense_id = tested_id AND decision IS NULL);
  ASSERT (SELECT count(*) FROM public.approvals WHERE expense_id = tested_id) = 1;
END;
$$;

ROLLBACK;
