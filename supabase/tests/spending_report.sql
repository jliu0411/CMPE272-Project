-- Run as the database owner on a fresh development database with all migrations applied.
BEGIN;

INSERT INTO auth.users (id, email, raw_user_meta_data) VALUES
  ('50000000-0000-0000-0000-000000000001', 'report-admin@example.test', '{"full_name":"Report Admin"}'),
  ('50000000-0000-0000-0000-000000000002', 'report-manager@example.test', '{"full_name":"Report Manager"}'),
  ('50000000-0000-0000-0000-000000000003', 'report-employee@example.test', '{"full_name":"Report Employee"}');

UPDATE public.profiles SET role = 'admin' WHERE id = '50000000-0000-0000-0000-000000000001';
UPDATE public.profiles SET role = 'manager' WHERE id = '50000000-0000-0000-0000-000000000002';

INSERT INTO public.expenses (employee_id, category, amount, currency, expense_date, description, status)
SELECT '50000000-0000-0000-0000-000000000003', category, amount, currency, expense_date::date, 'Report fixture', status
FROM (VALUES
  ('Meals', 10.05, 'USD', '2025-01-31', 'approved'),
  ('meals', 0.10, 'USD', '2025-02-01', 'pending'),
  ('Meals', 0.20, 'USD', '2025-02-01', 'pending'),
  ('Travel', 0.20, 'USD', '2025-02-28', 'rejected'),
  ('Travel', 99.00, 'USD', '2025-03-01', 'approved'),
  ('Meals', 22.30, 'EUR', '2025-02-28', 'approved')
) AS fixture(category, amount, currency, expense_date, status);

DO $$
DECLARE
  admin_id constant uuid := '50000000-0000-0000-0000-000000000001';
  manager_id constant uuid := '50000000-0000-0000-0000-000000000002';
  employee_id constant uuid := '50000000-0000-0000-0000-000000000003';
  rpc_signature constant text := 'public.rems_admin_spending_report(uuid,date,date)';
  actor_id uuid;
  report jsonb;
  row_data jsonb;
BEGIN
  ASSERT NOT has_function_privilege('anon', rpc_signature, 'EXECUTE');
  ASSERT NOT has_function_privilege('authenticated', rpc_signature, 'EXECUTE');
  ASSERT has_function_privilege('service_role', rpc_signature, 'EXECUTE');

  FOREACH actor_id IN ARRAY ARRAY[manager_id, employee_id] LOOP
    BEGIN
      PERFORM public.rems_admin_spending_report(actor_id, NULL, NULL);
      RAISE EXCEPTION 'A non-admin received spending data';
    EXCEPTION WHEN SQLSTATE 'PT403' THEN NULL;
    END;
  END LOOP;

  BEGIN
    PERFORM public.rems_admin_spending_report(admin_id, '2025-02-28', '2025-02-01');
    RAISE EXCEPTION 'An inverted date range was accepted';
  EXCEPTION WHEN SQLSTATE 'PT422' THEN NULL;
  END;

  report := public.rems_admin_spending_report(admin_id, NULL, NULL);
  ASSERT jsonb_array_length(report->'totals') = 2;
  ASSERT jsonb_array_length(report->'by_month') = 4;
  ASSERT report#>>'{by_month,0,month}' = '2025-03-01';
  ASSERT report#>>'{totals,0,currency}' = 'EUR' AND report#>>'{totals,0,total_amount}' = '22.30';
  ASSERT report#>>'{totals,0,approved_count}' = '1' AND report#>>'{totals,0,rejected_count}' = '0';
  ASSERT report#>'{totals,1}' = '{
    "currency":"USD","expense_count":5,"total_amount":"109.55",
    "approved_count":2,"pending_count":2,"rejected_count":1,
    "approved_amount":"109.05","pending_amount":"0.30","rejected_amount":"0.20"
  }'::jsonb;
  SELECT item INTO row_data FROM jsonb_array_elements(report->'by_category') AS item
  WHERE lower(item->>'category') = 'meals' AND item->>'currency' = 'USD';
  ASSERT row_data->>'expense_count' = '3' AND row_data->>'total_amount' = '10.35';

  report := public.rems_admin_spending_report(admin_id, '2025-02-01', '2025-02-28');
  ASSERT jsonb_array_length(report->'by_month') = 2;
  ASSERT jsonb_array_length(report->'by_category') = 3;
  ASSERT report#>'{totals,1}' = '{
    "currency":"USD","expense_count":3,"total_amount":"0.50",
    "approved_count":0,"pending_count":2,"rejected_count":1,
    "approved_amount":"0.00","pending_amount":"0.30","rejected_amount":"0.20"
  }'::jsonb;
  ASSERT report#>>'{by_month,1,month}' = '2025-02-01';
  ASSERT ((report#>'{by_month,1}') - 'month') = report#>'{totals,1}';

  report := public.rems_admin_spending_report(admin_id, '2025-03-01', NULL);
  ASSERT report#>>'{totals,0,total_amount}' = '99.00';
  report := public.rems_admin_spending_report(admin_id, NULL, '2025-01-31');
  ASSERT report#>>'{totals,0,total_amount}' = '10.05';
  report := public.rems_admin_spending_report(admin_id, '2025-02-01', '2025-02-01');
  ASSERT report#>>'{totals,0,total_amount}' = '0.30';
  report := public.rems_admin_spending_report(admin_id, '2024-12-01', '2024-12-31');
  ASSERT report = '{"totals":[],"by_category":[],"by_month":[]}'::jsonb;
END;
$$;

ROLLBACK;
