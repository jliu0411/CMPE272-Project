-- Run as the database owner on a fresh development database with all migrations applied.
BEGIN;

INSERT INTO auth.users (id, email, raw_user_meta_data) VALUES
  ('10000000-0000-0000-0000-000000000001', 'admin@example.test', '{"full_name":"Alex Admin"}'),
  ('10000000-0000-0000-0000-000000000002', 'reviewer@example.test', '{"full_name":"Morgan Reviewer"}'),
  ('10000000-0000-0000-0000-000000000003', 'employee@example.test', '{"full_name":"Jamie Employee"}'),
  ('10000000-0000-0000-0000-000000000004', 'backup@example.test', '{"full_name":"Casey Backup"}');

UPDATE public.profiles SET role = 'admin' WHERE id = '10000000-0000-0000-0000-000000000001';

DO $$
<<fixture>>
DECLARE
  admin_id constant uuid := '10000000-0000-0000-0000-000000000001';
  reviewer_id constant uuid := '10000000-0000-0000-0000-000000000002';
  employee_id constant uuid := '10000000-0000-0000-0000-000000000003';
  backup_id constant uuid := '10000000-0000-0000-0000-000000000004';
  expense_id constant uuid := '20000000-0000-0000-0000-000000000001';
  second_expense_id constant uuid := '20000000-0000-0000-0000-000000000002';
  rejected_expense_id constant uuid := '20000000-0000-0000-0000-000000000003';
  reviewer_expense_id constant uuid := '20000000-0000-0000-0000-000000000004';
  policy_values constant jsonb := '{"role":"employee","category":"Office Supplies","max_amount":"100.00","receipt_required":true,"active":true}';
  receipt constant jsonb := '{"storage_path":"test/receipt.pdf","original_name":"receipt.pdf","content_type":"application/pdf","size_bytes":8}';
  active_policy uuid;
  policy_history uuid;
  stats jsonb;
  result jsonb;
  audit_event jsonb;
BEGIN
  ASSERT NOT has_function_privilege('authenticated', 'public.rems_admin_save_policy(uuid,uuid,jsonb)', 'EXECUTE');
  ASSERT NOT has_function_privilege('authenticated', 'public.rems_admin_users(uuid,text,text,boolean,uuid,integer,integer)', 'EXECUTE');
  ASSERT NOT has_function_privilege('anon', 'public.rems_submit_expense(uuid,uuid,numeric,text,text,date,text,jsonb)', 'EXECUTE');
  ASSERT has_function_privilege('service_role', 'public.rems_admin_dashboard(uuid)', 'EXECUTE');
  ASSERT NOT has_function_privilege('authenticated', 'public.rems_admin_expense_audit_history(uuid,uuid,integer,integer)', 'EXECUTE');
  ASSERT NOT has_function_privilege('anon', 'public.rems_admin_expense_audit_history(uuid,uuid,integer,integer)', 'EXECUTE');
  ASSERT has_function_privilege('service_role', 'public.rems_admin_expense_audit_history(uuid,uuid,integer,integer)', 'EXECUTE');
  ASSERT NOT has_table_privilege('authenticated', 'public.profiles', 'UPDATE');
  ASSERT NOT (SELECT public FROM storage.buckets WHERE id = 'expense-receipts');

  stats := public.rems_admin_dashboard(admin_id);
  ASSERT (stats->>'total_users')::int = 4 AND (stats->>'total_employees')::int = 3;
  ASSERT (stats->>'total_managers')::int = 0 AND (stats->>'total_expenses')::int = 0;
  BEGIN
    PERFORM public.rems_admin_dashboard(employee_id);
    RAISE EXCEPTION 'Employee received dashboard data';
  EXCEPTION WHEN SQLSTATE 'PT403' THEN NULL;
  END;
  BEGIN
    PERFORM public.rems_admin_change_role(admin_id, admin_id, 'employee');
    RAISE EXCEPTION 'Self-demotion was allowed';
  EXCEPTION WHEN SQLSTATE 'PT409' THEN NULL;
  END;
  BEGIN
    PERFORM public.rems_admin_change_manager(admin_id, employee_id, employee_id);
    RAISE EXCEPTION 'Self-assignment was allowed';
  EXCEPTION WHEN SQLSTATE 'PT400' THEN NULL;
  END;
  BEGIN
    PERFORM public.rems_admin_change_manager(admin_id, employee_id, backup_id);
    RAISE EXCEPTION 'An employee was assigned as reviewer';
  EXCEPTION WHEN SQLSTATE 'PT400' THEN NULL;
  END;

  PERFORM public.rems_admin_change_role(admin_id, reviewer_id, 'manager');
  PERFORM public.rems_admin_change_role(admin_id, backup_id, 'manager');
  PERFORM public.rems_admin_change_manager(admin_id, employee_id, reviewer_id);
  PERFORM public.rems_admin_change_manager(admin_id, reviewer_id, admin_id);
  result := public.rems_admin_users(admin_id, 'revieWer', 'manager', true, NULL, 0, 25);
  ASSERT result->>'total' = '1' AND result#>>'{users,0,email}' = 'reviewer@example.test';
  ASSERT result#>>'{users,0,manager_name}' = 'Alex Admin';
  BEGIN
    PERFORM public.rems_admin_change_role(reviewer_id, reviewer_id, 'admin');
    RAISE EXCEPTION 'Manager elevated their own role';
  EXCEPTION WHEN SQLSTATE 'PT403' THEN NULL;
  END;
  ASSERT public.rems_admin_change_role(admin_id, reviewer_id, 'employee')->>'role' = 'employee';
  PERFORM public.rems_admin_change_role(admin_id, reviewer_id, 'manager');

  active_policy := (public.rems_admin_save_policy(admin_id, NULL, policy_values)->>'id')::uuid;
  BEGIN
    PERFORM public.rems_admin_save_policy(admin_id, NULL, policy_values || '{"category":"office supplies"}');
    RAISE EXCEPTION 'A case-insensitive duplicate active policy was created';
  EXCEPTION WHEN SQLSTATE 'PT409' THEN NULL;
  END;
  policy_history := (public.rems_admin_save_policy(admin_id, NULL, policy_values || '{"active":false}')->>'id')::uuid;
  BEGIN
    PERFORM public.rems_admin_save_policy(admin_id, policy_history, '{"active":true}');
    RAISE EXCEPTION 'An inactive duplicate policy was activated';
  EXCEPTION WHEN SQLSTATE 'PT409' THEN NULL;
  END;
  BEGIN
    PERFORM public.rems_admin_save_policy(admin_id, active_policy, '{"max_amount":"100.001"}');
    RAISE EXCEPTION 'An invalid reimbursement limit was saved';
  EXCEPTION WHEN SQLSTATE 'PT400' THEN NULL;
  END;
  PERFORM public.rems_admin_save_policy(admin_id, NULL,
    policy_values || '{"role":"manager","max_amount":"250.00","receipt_required":false}');

  BEGIN
    PERFORM public.rems_submit_expense(employee_id, expense_id, 100, 'USD', 'Office Supplies', current_date, 'Missing receipt', NULL);
    RAISE EXCEPTION 'An expense was accepted without the required receipt';
  EXCEPTION WHEN SQLSTATE 'PT400' THEN
    ASSERT SQLERRM = 'Attach a receipt for Office Supplies expenses.';
  END;
  BEGIN
    PERFORM public.rems_submit_expense(employee_id, expense_id, 100.01, 'USD', 'office supplies', current_date, 'Above the cap', receipt);
    RAISE EXCEPTION 'An expense exceeded the cap for a case-insensitive policy match';
  EXCEPTION WHEN SQLSTATE 'PT400' THEN
    ASSERT SQLERRM = 'The reimbursement limit for office supplies is USD 100.00 per expense.';
  END;
  PERFORM public.rems_submit_expense(employee_id, expense_id, 100.00, 'USD', 'Office Supplies', current_date, 'At the cap', receipt);
  ASSERT EXISTS (SELECT 1 FROM public.receipts r WHERE r.expense_id = fixture.expense_id AND r.storage_path = receipt->>'storage_path');
  ASSERT EXISTS (SELECT 1 FROM public.expenses e WHERE e.id = expense_id AND e.assigned_manager_id IS NULL AND e.status = 'pending');
  -- Legacy assignments remain visible in historical admin reports and audit events.
  UPDATE public.expenses SET assigned_manager_id = reviewer_id WHERE id = expense_id;
  ASSERT public.rems_reviewable_receipt(backup_id, (
    SELECT r.id FROM public.receipts r WHERE r.expense_id = fixture.expense_id
  ))->>'storage_path' = receipt->>'storage_path';
  stats := public.rems_admin_dashboard(admin_id);
  ASSERT stats->>'pending' = '1' AND stats#>>'{amounts,0,pending_amount}' = '100.00';
  BEGIN
    PERFORM public.rems_admin_change_manager(admin_id, employee_id, NULL);
    RAISE EXCEPTION 'Assignment was removed while a request was pending';
  EXCEPTION WHEN SQLSTATE 'PT409' THEN NULL;
  END;
  BEGIN
    PERFORM public.rems_review_expense(employee_id, expense_id, 'approved', NULL);
    RAISE EXCEPTION 'Employee approved an expense';
  EXCEPTION WHEN SQLSTATE 'PT403' THEN NULL;
  END;
  PERFORM public.rems_review_expense(reviewer_id, expense_id, 'approved', NULL);
  stats := public.rems_admin_dashboard(admin_id);
  ASSERT stats->>'approved' = '1' AND stats->>'pending' = '0';
  ASSERT stats#>>'{amounts,0,approved_amount}' = '100.00';

  PERFORM public.rems_admin_save_policy(admin_id, active_policy, '{"max_amount":"75.05","receipt_required":false}');
  PERFORM public.rems_submit_expense(employee_id, second_expense_id, 75.05, 'USD', 'Office Supplies', current_date, 'Updated policy', NULL);
  PERFORM public.rems_submit_expense(employee_id, rejected_expense_id, 0.10, 'USD', 'Meals', current_date, 'No matching policy', NULL);
  PERFORM public.rems_submit_expense(reviewer_id, reviewer_expense_id, 100.01, 'USD', 'Office Supplies', current_date, 'Manager policy', NULL);
  UPDATE public.expenses SET assigned_manager_id = reviewer_id WHERE id IN (second_expense_id, rejected_expense_id);
  UPDATE public.expenses SET assigned_manager_id = admin_id WHERE id = reviewer_expense_id;

  result := public.rems_admin_change_manager(admin_id, employee_id, backup_id);
  ASSERT result->>'pending_moved' = '2';
  ASSERT (SELECT assigned_manager_id = reviewer_id FROM public.expenses WHERE id = expense_id);
  ASSERT (SELECT assigned_manager_id = backup_id FROM public.expenses WHERE id = second_expense_id);
  ASSERT (SELECT count(*) FROM public.audit_logs a WHERE a.action = 'expense_reassigned'
    AND a.expense_id IN (second_expense_id, rejected_expense_id)) = 2;
  ASSERT NOT EXISTS (SELECT 1 FROM public.audit_logs a WHERE a.action = 'expense_reassigned'
    AND a.expense_id = fixture.expense_id);
  ASSERT public.rems_reviewable_expense(reviewer_id, second_expense_id)->>'id' = second_expense_id::text;
  PERFORM public.rems_review_expense(backup_id, second_expense_id, 'approved', NULL);
  PERFORM public.rems_review_expense(backup_id, rejected_expense_id, 'rejected', 'Outside reimbursement scope');
  PERFORM public.rems_admin_change_manager(admin_id, employee_id, NULL);

  -- Existing decisions recovered after an interruption retain their original approval and audit rows.
  UPDATE public.expenses SET status = 'pending' WHERE id = second_expense_id;
  BEGIN
    PERFORM public.rems_admin_change_manager(admin_id, employee_id, reviewer_id);
    RAISE EXCEPTION 'A pending request with a saved decision was moved';
  EXCEPTION WHEN SQLSTATE 'PT409' THEN NULL;
  END;
  PERFORM public.rems_review_expense(backup_id, second_expense_id, 'approved', NULL);
  ASSERT (SELECT count(*) FROM public.approvals a WHERE a.expense_id = second_expense_id) = 1;
  ASSERT (SELECT count(*) FROM public.audit_logs a WHERE a.expense_id = second_expense_id AND a.action = 'expense_approved') = 1;

  result := public.rems_admin_expense_audit_history(admin_id, second_expense_id, 0, 25);
  ASSERT result->>'total' = '3';
  SELECT entry INTO audit_event FROM jsonb_array_elements(result->'events') AS entry
  WHERE entry->>'action' = 'expense_reassigned';
  ASSERT audit_event->>'expense_id' = second_expense_id::text AND audit_event->>'actor_id' = admin_id::text;
  ASSERT audit_event->>'actor_name' = 'Alex Admin' AND audit_event->>'created_at' IS NOT NULL;
  ASSERT audit_event#>>'{assignment,previous_manager_id}' = reviewer_id::text;
  ASSERT audit_event#>>'{assignment,previous_manager_name}' = 'Morgan Reviewer';
  ASSERT audit_event#>>'{assignment,manager_id}' = backup_id::text;
  ASSERT audit_event#>>'{assignment,manager_name}' = 'Casey Backup';
  ASSERT EXISTS (SELECT 1 FROM jsonb_array_elements(result->'events') AS entry
    WHERE entry->>'action' = 'expense_submitted' AND entry->>'actor_id' = employee_id::text);
  ASSERT EXISTS (SELECT 1 FROM jsonb_array_elements(result->'events') AS entry
    WHERE entry->>'action' = 'expense_approved' AND entry->>'actor_id' = backup_id::text);

  -- Even a legacy event carrying private fields must return only its public-safe projection.
  UPDATE public.audit_logs SET
    details = details || '{"reason":"private review note","storage_path":"private receipt key","email":"private@example.test"}',
    created_at = created_at + interval '1 second'
  WHERE action = 'expense_rejected' AND audit_logs.expense_id = rejected_expense_id;
  result := public.rems_admin_expense_audit_history(admin_id, rejected_expense_id, 0, 1);
  ASSERT result->>'total' = '3' AND jsonb_array_length(result->'events') = 1;
  ASSERT result#>>'{events,0,action}' = 'expense_rejected' AND result#>>'{events,0,actor_id}' = backup_id::text;
  ASSERT NOT ((result#>'{events,0}') ? 'details');
  ASSERT strpos(result::text, 'private') = 0;
  result := public.rems_admin_expense_audit_history(admin_id, rejected_expense_id, 1, 1);
  ASSERT result->>'total' = '3' AND result#>>'{events,0,action}' <> 'expense_rejected';
  BEGIN
    PERFORM public.rems_admin_expense_audit_history(backup_id, rejected_expense_id, 0, 25);
    RAISE EXCEPTION 'An assigned manager was allowed to read the audit history';
  EXCEPTION WHEN SQLSTATE 'PT403' THEN NULL;
  END;
  BEGIN
    PERFORM public.rems_admin_expense_audit_history(employee_id, rejected_expense_id, 0, 25);
    RAISE EXCEPTION 'An employee was allowed to read the audit history';
  EXCEPTION WHEN SQLSTATE 'PT403' THEN NULL;
  END;
  BEGIN
    PERFORM public.rems_admin_expense_audit_history(admin_id, gen_random_uuid(), 0, 25);
    RAISE EXCEPTION 'An unknown expense returned audit history';
  EXCEPTION WHEN SQLSTATE 'PT404' THEN NULL;
  END;

  PERFORM public.rems_admin_save_policy(admin_id, active_policy, '{"active":false}');
  PERFORM public.rems_admin_save_policy(admin_id, policy_history, '{"active":true}');
  result := public.rems_admin_policies(admin_id, 0, 1);
  ASSERT result->>'total' = '3' AND jsonb_array_length(result->'policies') = 1;
  result := public.rems_admin_expenses(admin_id, 'jaMie', 'approved', 'office supplies', 'amount_asc', 1, 1);
  ASSERT result->>'total' = '2' AND result#>>'{expenses,0,id}' = expense_id::text;
  ASSERT result#>>'{expenses,0,amount}' = '100.00' AND result#>>'{expenses,0,manager_name}' = 'Morgan Reviewer';
  ASSERT NOT (result#>'{expenses,0}' ? 'storage_path');

  stats := public.rems_admin_dashboard(admin_id);
  ASSERT stats->>'total_expenses' = '4' AND stats->>'total_managers' = '2';
  ASSERT stats->>'approved' = '2' AND stats->>'rejected' = '1' AND stats->>'pending' = '1';
  ASSERT stats#>>'{amounts,0,approved_amount}' = '175.05' AND stats#>>'{amounts,0,pending_amount}' = '100.01';
  ASSERT EXISTS (SELECT 1 FROM public.audit_logs WHERE actor_id = admin_id AND action = 'user_role_changed'
    AND details->>'target_id' = reviewer_id::text AND details#>>'{previous,role}' = 'employee'
    AND details#>>'{updated,role}' = 'manager' AND created_at IS NOT NULL);
  ASSERT EXISTS (SELECT 1 FROM public.audit_logs WHERE actor_id = admin_id AND action = 'user_manager_changed'
    AND details#>>'{previous,manager_id}' = reviewer_id::text AND details#>>'{updated,manager_id}' = backup_id::text
    AND details->>'pending_moved' = '2');
  ASSERT (SELECT count(DISTINCT action) FROM public.audit_logs
    WHERE actor_id = admin_id AND action IN ('policy_created','policy_updated','policy_activated','policy_deactivated')) = 4;
END;
$$;

SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claim.sub', '10000000-0000-0000-0000-000000000004', true);
DO $$
BEGIN
  ASSERT (SELECT count(*) FROM public.expenses) = 3;
  ASSERT NOT EXISTS (SELECT 1 FROM public.expenses WHERE id = '20000000-0000-0000-0000-000000000004');
  ASSERT NOT EXISTS (SELECT 1 FROM public.audit_logs);
END;
$$;
SELECT set_config('request.jwt.claim.sub', '10000000-0000-0000-0000-000000000003', true);
DO $$
BEGIN
  ASSERT (SELECT count(*) FROM public.expenses) = 3;
  ASSERT NOT EXISTS (SELECT 1 FROM public.expenses WHERE id = '20000000-0000-0000-0000-000000000004');
  ASSERT NOT EXISTS (SELECT 1 FROM public.audit_logs);
END;
$$;
RESET ROLE;

-- Inject an audit failure and verify the corresponding role write rolls back.
ALTER TABLE public.audit_logs ADD CONSTRAINT test_role_audit_failure
CHECK (action <> 'user_role_changed' OR details#>>'{updated,role}' <> 'admin');

DO $$
BEGIN
  BEGIN
    PERFORM public.rems_admin_change_role('10000000-0000-0000-0000-000000000001', '10000000-0000-0000-0000-000000000003', 'admin');
    RAISE EXCEPTION 'A role change succeeded despite its audit log failure';
  EXCEPTION WHEN check_violation THEN NULL;
  END;
  ASSERT (SELECT role = 'employee' FROM public.profiles WHERE id = '10000000-0000-0000-0000-000000000003');
END;
$$;

ALTER TABLE public.audit_logs ADD CONSTRAINT test_expense_audit_failure
CHECK (action <> 'expense_reassigned' OR expense_id <> '20000000-0000-0000-0000-000000000004');

DO $$
DECLARE
  admin_id constant uuid := '10000000-0000-0000-0000-000000000001';
  reviewer_id constant uuid := '10000000-0000-0000-0000-000000000002';
  backup_id constant uuid := '10000000-0000-0000-0000-000000000004';
BEGIN
  BEGIN
    PERFORM public.rems_admin_change_manager(admin_id, reviewer_id, backup_id);
    RAISE EXCEPTION 'A reassignment succeeded despite its expense audit failure';
  EXCEPTION WHEN check_violation THEN NULL;
  END;
  ASSERT (SELECT manager_id = admin_id FROM public.profiles WHERE id = reviewer_id);
  ASSERT (SELECT assigned_manager_id = admin_id FROM public.expenses
    WHERE id = '20000000-0000-0000-0000-000000000004');
END;
$$;

ROLLBACK;
