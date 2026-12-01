BEGIN;

-- Profile changes are exclusive with expense submissions and decisions.
-- Other workflow calls share the lock and can run concurrently.
CREATE FUNCTION private.rems_lock_workflow(exclusive_lock boolean)
RETURNS void LANGUAGE plpgsql SET search_path = '' AS $$
BEGIN
  IF exclusive_lock THEN
    PERFORM pg_advisory_xact_lock(1380273491, 1);
  ELSE
    PERFORM pg_advisory_xact_lock_shared(1380273491, 1);
  END IF;
END;
$$;

CREATE FUNCTION private.rems_require_admin(actor_id uuid)
RETURNS void LANGUAGE plpgsql STABLE SET search_path = '' AS $$
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM public.profiles p WHERE p.id = actor_id AND p.role = 'admin'
  ) THEN
    RAISE SQLSTATE 'PT403' USING MESSAGE = 'Administrator access is required.';
  END IF;
END;
$$;

REVOKE ALL ON FUNCTION private.rems_lock_workflow(boolean),
  private.rems_require_admin(uuid) FROM PUBLIC, anon, authenticated;

CREATE INDEX expenses_pending_employee_idx ON public.expenses (employee_id) WHERE status = 'pending';

CREATE FUNCTION public.rems_admin_dashboard(p_actor_id uuid)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM private.rems_require_admin(p_actor_id);
  RETURN (
    WITH users AS (
      SELECT count(*) AS total_users,
             count(*) FILTER (WHERE role = 'employee') AS total_employees,
             count(*) FILTER (WHERE role = 'manager') AS total_managers
      FROM public.profiles
    ), expenses AS (
      SELECT count(*) AS total_expenses,
             count(*) FILTER (WHERE status = 'pending') AS pending,
             count(*) FILTER (WHERE status = 'approved') AS approved,
             count(*) FILTER (WHERE status = 'rejected') AS rejected
      FROM public.expenses
    ), amounts AS (
      SELECT currency,
             coalesce(sum(amount) FILTER (WHERE status = 'approved'), 0.00)::text AS approved_amount,
             coalesce(sum(amount) FILTER (WHERE status = 'pending'), 0.00)::text AS pending_amount
      FROM public.expenses
      WHERE status IN ('pending', 'approved')
      GROUP BY currency
    )
    SELECT to_jsonb(users) || to_jsonb(expenses) || jsonb_build_object(
      'amounts', coalesce((SELECT jsonb_agg(to_jsonb(amounts) ORDER BY currency) FROM amounts), '[]')
    )
    FROM users CROSS JOIN expenses
  );
END;
$$;

CREATE FUNCTION public.rems_admin_users(
  p_actor_id uuid, p_search text, p_role text, p_reviewers_only boolean,
  p_exclude_id uuid, p_offset integer, p_limit integer
)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM private.rems_require_admin(p_actor_id);
  RETURN (
    WITH matching AS (
      SELECT p.id, p.full_name, u.email, p.role, p.manager_id,
             coalesce(nullif(btrim(m.full_name), ''), mu.email) AS manager_name, p.created_at
      FROM public.profiles p
      JOIN auth.users u ON u.id = p.id
      LEFT JOIN public.profiles m ON m.id = p.manager_id
      LEFT JOIN auth.users mu ON mu.id = m.id
      WHERE (p_role IS NULL OR p.role = p_role)
        AND (NOT p_reviewers_only OR p.role IN ('manager', 'admin'))
        AND (p_exclude_id IS NULL OR p.id <> p_exclude_id)
        AND (p_search = '' OR strpos(lower(p.full_name), lower(p_search)) > 0
             OR strpos(lower(u.email), lower(p_search)) > 0)
    ), page AS (
      SELECT * FROM matching ORDER BY lower(full_name), id OFFSET p_offset LIMIT p_limit
    )
    SELECT jsonb_build_object(
      'users', coalesce((SELECT jsonb_agg(to_jsonb(page) ORDER BY lower(full_name), id) FROM page), '[]'),
      'total', (SELECT count(*) FROM matching)
    )
  );
END;
$$;

CREATE FUNCTION public.rems_admin_change_role(p_actor_id uuid, p_target_id uuid, p_role text)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  old_role text;
BEGIN
  PERFORM private.rems_lock_workflow(true);
  PERFORM private.rems_require_admin(p_actor_id);
  SELECT role INTO old_role FROM public.profiles WHERE id = p_target_id FOR UPDATE;
  IF NOT FOUND THEN
    RAISE SQLSTATE 'PT404' USING MESSAGE = 'User not found.';
  END IF;
  IF old_role = p_role THEN
    RETURN jsonb_build_object('id', p_target_id, 'role', old_role);
  END IF;
  IF p_actor_id = p_target_id THEN
    RAISE SQLSTATE 'PT409' USING MESSAGE = 'You cannot demote your own administrator account.';
  END IF;
  IF old_role IN ('manager', 'admin') AND p_role = 'employee' AND (
    EXISTS (SELECT 1 FROM public.profiles WHERE manager_id = p_target_id)
    OR EXISTS (SELECT 1 FROM public.expenses WHERE assigned_manager_id = p_target_id AND status = 'pending')
    OR EXISTS (
      SELECT 1 FROM public.approvals a JOIN public.expenses e ON e.id = a.expense_id
      WHERE a.reviewer_id = p_target_id AND e.status = 'pending'
    )
  ) THEN
    RAISE SQLSTATE 'PT409' USING MESSAGE = 'Reassign this reviewer''s users and resolve or transfer pending expenses before changing their role.';
  END IF;

  UPDATE public.profiles SET role = p_role WHERE id = p_target_id;
  INSERT INTO public.audit_logs (actor_id, action, details)
  VALUES (p_actor_id, 'user_role_changed', jsonb_build_object(
    'target_id', p_target_id, 'previous', jsonb_build_object('role', old_role),
    'updated', jsonb_build_object('role', p_role)
  ));
  RETURN jsonb_build_object('id', p_target_id, 'role', p_role);
END;
$$;

CREATE FUNCTION public.rems_admin_change_manager(p_actor_id uuid, p_target_id uuid, p_manager_id uuid)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  old_manager_id uuid;
  moved bigint := 0;
BEGIN
  PERFORM private.rems_lock_workflow(true);
  PERFORM private.rems_require_admin(p_actor_id);
  SELECT manager_id INTO old_manager_id FROM public.profiles WHERE id = p_target_id FOR UPDATE;
  IF NOT FOUND THEN
    RAISE SQLSTATE 'PT404' USING MESSAGE = 'User not found.';
  END IF;
  IF p_manager_id = p_target_id THEN
    RAISE SQLSTATE 'PT400' USING MESSAGE = 'A user cannot be assigned as their own manager.';
  END IF;
  IF p_manager_id IS NOT NULL AND NOT EXISTS (
    SELECT 1 FROM public.profiles WHERE id = p_manager_id AND role IN ('manager', 'admin')
  ) THEN
    RAISE SQLSTATE 'PT400' USING MESSAGE = 'Select an existing manager or administrator.';
  END IF;
  IF old_manager_id IS NOT DISTINCT FROM p_manager_id AND NOT EXISTS (
    SELECT 1 FROM public.expenses
    WHERE employee_id = p_target_id AND status = 'pending'
      AND assigned_manager_id IS DISTINCT FROM p_manager_id
  ) THEN
    RETURN jsonb_build_object('id', p_target_id, 'manager_id', p_manager_id, 'pending_moved', moved);
  END IF;
  IF p_manager_id IS NULL AND EXISTS (
    SELECT 1 FROM public.expenses WHERE employee_id = p_target_id AND status = 'pending'
  ) THEN
    RAISE SQLSTATE 'PT409' USING MESSAGE = 'Assign another reviewer or resolve pending expenses before removing this assignment.';
  END IF;
  IF EXISTS (
    SELECT 1 FROM public.expenses e JOIN public.approvals a ON a.expense_id = e.id
    WHERE e.employee_id = p_target_id AND e.status = 'pending'
      AND e.assigned_manager_id IS DISTINCT FROM p_manager_id
  ) THEN
    RAISE SQLSTATE 'PT409' USING MESSAGE = 'A pending expense has a saved decision. Ask its reviewer to retry that decision before reassigning.';
  END IF;

  UPDATE public.profiles SET manager_id = p_manager_id WHERE id = p_target_id;
  UPDATE public.expenses SET assigned_manager_id = p_manager_id, updated_at = now()
  WHERE employee_id = p_target_id AND status = 'pending'
    AND assigned_manager_id IS DISTINCT FROM p_manager_id;
  GET DIAGNOSTICS moved = ROW_COUNT;
  INSERT INTO public.audit_logs (actor_id, action, details)
  VALUES (p_actor_id, 'user_manager_changed', jsonb_build_object(
    'target_id', p_target_id, 'previous', jsonb_build_object('manager_id', old_manager_id),
    'updated', jsonb_build_object('manager_id', p_manager_id), 'pending_moved', moved
  ));
  RETURN jsonb_build_object('id', p_target_id, 'manager_id', p_manager_id, 'pending_moved', moved);
END;
$$;

CREATE FUNCTION public.rems_admin_policies(p_actor_id uuid, p_offset integer, p_limit integer)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM private.rems_require_admin(p_actor_id);
  RETURN (
    WITH page AS (
      SELECT id, role, category, max_amount::text, receipt_required, active, updated_at
      FROM public.policies ORDER BY role, lower(category), active DESC, id
      OFFSET p_offset LIMIT p_limit
    )
    SELECT jsonb_build_object(
      'policies', coalesce((SELECT jsonb_agg(to_jsonb(page) ORDER BY role, lower(category), active DESC, id) FROM page), '[]'),
      'total', (SELECT count(*) FROM public.policies)
    )
  );
END;
$$;

CREATE FUNCTION public.rems_admin_save_policy(p_actor_id uuid, p_policy_id uuid, p_changes jsonb)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  previous_policy public.policies%ROWTYPE;
  saved_policy public.policies%ROWTYPE;
  event_action text;
  limit_value numeric;
  conflict_index text;
BEGIN
  PERFORM private.rems_lock_workflow(false);
  PERFORM private.rems_require_admin(p_actor_id);

  IF p_changes ? 'max_amount' THEN
    limit_value := (p_changes->>'max_amount')::numeric;
    IF limit_value IS NULL OR limit_value < 0 OR limit_value > 9999999999.99
      OR limit_value <> round(limit_value, 2) THEN
      RAISE SQLSTATE 'PT400' USING MESSAGE = 'Enter a valid reimbursement limit with at most two decimal places.';
    END IF;
  END IF;

  IF p_policy_id IS NULL THEN
    INSERT INTO public.policies (role, category, max_amount, receipt_required, active)
    VALUES (p_changes->>'role', p_changes->>'category', limit_value,
            (p_changes->>'receipt_required')::boolean, (p_changes->>'active')::boolean)
    RETURNING * INTO saved_policy;
    event_action := 'policy_created';
  ELSE
    SELECT * INTO previous_policy FROM public.policies WHERE id = p_policy_id FOR UPDATE;
    IF NOT FOUND THEN
      RAISE SQLSTATE 'PT404' USING MESSAGE = 'Policy not found.';
    END IF;
    UPDATE public.policies SET
      role = coalesce(p_changes->>'role', role),
      category = coalesce(p_changes->>'category', category),
      max_amount = coalesce(limit_value, max_amount),
      receipt_required = coalesce((p_changes->>'receipt_required')::boolean, receipt_required),
      active = coalesce((p_changes->>'active')::boolean, active),
      updated_at = now()
    WHERE id = p_policy_id RETURNING * INTO saved_policy;
    event_action := CASE
      WHEN saved_policy.active AND NOT previous_policy.active THEN 'policy_activated'
      WHEN NOT saved_policy.active AND previous_policy.active THEN 'policy_deactivated'
      ELSE 'policy_updated'
    END;
  END IF;

  INSERT INTO public.audit_logs (actor_id, action, details)
  VALUES (p_actor_id, event_action, jsonb_build_object(
    'target_id', saved_policy.id, 'previous', to_jsonb(previous_policy), 'updated', to_jsonb(saved_policy)
  ));
  RETURN to_jsonb(saved_policy) || jsonb_build_object('max_amount', saved_policy.max_amount::text);
EXCEPTION WHEN unique_violation THEN
  GET STACKED DIAGNOSTICS conflict_index = CONSTRAINT_NAME;
  IF conflict_index = 'policies_active_role_category_unique' THEN
    RAISE SQLSTATE 'PT409' USING MESSAGE = 'An active policy already exists for this role and category.';
  END IF;
  RAISE;
END;
$$;

CREATE FUNCTION public.rems_admin_expenses(
  p_actor_id uuid, p_search text, p_status text, p_category text, p_sort text,
  p_offset integer, p_limit integer
)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM private.rems_require_admin(p_actor_id);
  RETURN (
    WITH matching AS (
      SELECT e.id, e.category, e.amount, e.currency, e.expense_date, e.created_at, e.status,
             coalesce(nullif(btrim(p.full_name), ''), u.email) AS employee_name,
             e.assigned_manager_id, coalesce(nullif(btrim(m.full_name), ''), mu.email) AS manager_name
      FROM public.expenses e
      JOIN public.profiles p ON p.id = e.employee_id
      JOIN auth.users u ON u.id = p.id
      LEFT JOIN public.profiles m ON m.id = e.assigned_manager_id
      LEFT JOIN auth.users mu ON mu.id = m.id
      WHERE (p_status IS NULL OR e.status = p_status)
        AND (p_category IS NULL OR lower(e.category) = lower(p_category))
        AND (p_search = '' OR strpos(lower(p.full_name), lower(p_search)) > 0)
    ), page AS (
      SELECT matching.*, row_number() OVER (
        ORDER BY CASE WHEN p_sort IN ('amount_desc', 'amount_asc') THEN currency END,
                 CASE WHEN p_sort = 'amount_desc' THEN amount END DESC,
                 CASE WHEN p_sort = 'amount_asc' THEN amount END,
                 CASE WHEN p_sort = 'date_asc' THEN expense_date END,
                 expense_date DESC, created_at DESC, id
      ) AS sort_order
      FROM matching ORDER BY sort_order OFFSET p_offset LIMIT p_limit
    )
    SELECT jsonb_build_object(
      'expenses', coalesce((SELECT jsonb_agg(
        (to_jsonb(page) - 'sort_order') || jsonb_build_object('amount', amount::text)
        ORDER BY sort_order
      ) FROM page), '[]'),
      'total', (SELECT count(*) FROM matching),
      'categories', coalesce((
        SELECT jsonb_agg(category ORDER BY lower(category))
        FROM (SELECT min(category) AS category FROM public.expenses GROUP BY lower(category)) AS categories
      ), '[]')
    )
  );
END;
$$;

-- Resolve the current manager and policy in the same transaction as the expense.
-- Receipt bytes are uploaded privately before this call; the metadata commits with the expense.
CREATE FUNCTION public.rems_submit_expense(
  p_employee_id uuid, p_expense_id uuid, p_amount numeric, p_currency text,
  p_category text, p_expense_date date, p_description text, p_receipt jsonb
)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  submitter public.profiles%ROWTYPE;
  rule public.policies%ROWTYPE;
  duplicate_found boolean;
BEGIN
  PERFORM private.rems_lock_workflow(false);
  SELECT * INTO submitter FROM public.profiles WHERE id = p_employee_id;
  IF NOT FOUND THEN
    RAISE SQLSTATE 'PT404' USING MESSAGE = 'Employee profile not found';
  END IF;
  IF submitter.manager_id IS NULL THEN
    RAISE SQLSTATE 'PT409' USING MESSAGE = 'No manager assigned. Contact an administrator.';
  END IF;
  IF NOT EXISTS (
    SELECT 1 FROM public.profiles WHERE id = submitter.manager_id AND role IN ('manager', 'admin')
  ) THEN
    RAISE SQLSTATE 'PT409' USING MESSAGE = 'Assigned reviewer is not a manager or admin';
  END IF;

  SELECT * INTO rule FROM public.policies
  WHERE active AND role = submitter.role AND lower(category) = lower(p_category);
  IF FOUND THEN
    IF p_amount > rule.max_amount THEN
      RAISE SQLSTATE 'PT400' USING MESSAGE = format(
        'The reimbursement limit for %s is %s %s per expense.', p_category, p_currency,
        to_char(rule.max_amount, 'FM9,999,999,990.00')
      );
    END IF;
    IF rule.receipt_required AND p_receipt IS NULL THEN
      RAISE SQLSTATE 'PT400' USING MESSAGE = format('Attach a receipt for %s expenses.', p_category);
    END IF;
  END IF;

  SELECT EXISTS (
    SELECT 1 FROM public.expenses WHERE employee_id = p_employee_id
      AND expense_date = p_expense_date AND amount = p_amount AND currency = p_currency
  ) INTO duplicate_found;
  INSERT INTO public.expenses (
    id, employee_id, assigned_manager_id, amount, currency, category,
    expense_date, description, possible_duplicate
  ) VALUES (
    p_expense_id, p_employee_id, submitter.manager_id, p_amount, p_currency, p_category,
    p_expense_date, p_description, duplicate_found
  );

  IF p_receipt IS NOT NULL THEN
    INSERT INTO public.receipts (expense_id, storage_path, original_name, content_type, size_bytes)
    VALUES (p_expense_id, p_receipt->>'storage_path', p_receipt->>'original_name',
            p_receipt->>'content_type', (p_receipt->>'size_bytes')::bigint);
  END IF;

  INSERT INTO public.audit_logs (expense_id, actor_id, action, details)
  VALUES (p_expense_id, p_employee_id, 'expense_submitted', jsonb_build_object(
    'category', p_category, 'amount', p_amount::text, 'currency', p_currency
  ));
  RETURN jsonb_build_object('id', p_expense_id, 'status', 'pending', 'amount', p_amount::text,
    'currency', p_currency, 'category', p_category, 'message', 'Expense submitted successfully');
END;
$$;

CREATE FUNCTION public.rems_review_expense(
  p_reviewer_id uuid, p_expense_id uuid, p_decision text, p_reason text
)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  reviewer_role text;
  expense public.expenses%ROWTYPE;
  review public.approvals%ROWTYPE;
BEGIN
  PERFORM private.rems_lock_workflow(false);
  SELECT role INTO reviewer_role FROM public.profiles WHERE id = p_reviewer_id;
  IF reviewer_role IS NULL OR reviewer_role NOT IN ('manager', 'admin') THEN
    RAISE SQLSTATE 'PT403' USING MESSAGE = 'Reviewer access is required.';
  END IF;

  SELECT * INTO expense FROM public.expenses WHERE id = p_expense_id FOR UPDATE;
  IF NOT FOUND THEN
    RAISE SQLSTATE 'PT404' USING MESSAGE = 'Expense not found.';
  END IF;
  IF expense.employee_id = p_reviewer_id OR (
    reviewer_role = 'manager' AND expense.assigned_manager_id IS DISTINCT FROM p_reviewer_id
  ) THEN
    RAISE SQLSTATE 'PT403' USING MESSAGE = 'You cannot review this expense.';
  END IF;
  IF expense.status <> 'pending' THEN
    RAISE SQLSTATE 'PT409' USING MESSAGE = 'This expense has already been reviewed.';
  END IF;

  -- An interrupted request from the previous API can be retried with its original values.
  SELECT * INTO review FROM public.approvals WHERE expense_id = p_expense_id
  ORDER BY decided_at, id LIMIT 1;
  IF FOUND THEN
    IF EXISTS (SELECT 1 FROM public.approvals WHERE expense_id = p_expense_id AND id <> review.id) THEN
      RAISE SQLSTATE 'PT409' USING MESSAGE = 'This expense has multiple existing approval records.';
    END IF;
    IF review.reviewer_id <> p_reviewer_id OR review.decision <> p_decision
      OR nullif(btrim(review.reason), '') IS DISTINCT FROM p_reason THEN
      RAISE SQLSTATE 'PT409' USING MESSAGE = 'A different decision is already saved.';
    END IF;
  ELSE
    INSERT INTO public.approvals (expense_id, reviewer_id, decision, reason)
    VALUES (p_expense_id, p_reviewer_id, p_decision, p_reason) RETURNING * INTO review;
  END IF;

  INSERT INTO public.audit_logs (expense_id, actor_id, action, details, created_at)
  SELECT p_expense_id, p_reviewer_id, 'expense_' || p_decision,
         jsonb_build_object('previous_status', 'pending', 'status', p_decision), review.decided_at
  WHERE NOT EXISTS (
    SELECT 1 FROM public.audit_logs
    WHERE expense_id = p_expense_id AND actor_id = p_reviewer_id AND action = 'expense_' || p_decision
  );

  UPDATE public.expenses SET status = p_decision, updated_at = review.decided_at
  WHERE id = p_expense_id;
  RETURN jsonb_build_object('expense_id', p_expense_id, 'approval_id', review.id,
    'status', p_decision, 'decided_at', review.decided_at, 'message', 'Expense decision submitted successfully');
END;
$$;

REVOKE ALL ON FUNCTION
  public.rems_admin_dashboard(uuid),
  public.rems_admin_users(uuid, text, text, boolean, uuid, integer, integer),
  public.rems_admin_change_role(uuid, uuid, text),
  public.rems_admin_change_manager(uuid, uuid, uuid),
  public.rems_admin_policies(uuid, integer, integer),
  public.rems_admin_save_policy(uuid, uuid, jsonb),
  public.rems_admin_expenses(uuid, text, text, text, text, integer, integer),
  public.rems_submit_expense(uuid, uuid, numeric, text, text, date, text, jsonb),
  public.rems_review_expense(uuid, uuid, text, text)
FROM PUBLIC, anon, authenticated;

GRANT EXECUTE ON FUNCTION
  public.rems_admin_dashboard(uuid),
  public.rems_admin_users(uuid, text, text, boolean, uuid, integer, integer),
  public.rems_admin_change_role(uuid, uuid, text),
  public.rems_admin_change_manager(uuid, uuid, uuid),
  public.rems_admin_policies(uuid, integer, integer),
  public.rems_admin_save_policy(uuid, uuid, jsonb),
  public.rems_admin_expenses(uuid, text, text, text, text, integer, integer),
  public.rems_submit_expense(uuid, uuid, numeric, text, text, date, text, jsonb),
  public.rems_review_expense(uuid, uuid, text, text)
TO service_role;

NOTIFY pgrst, 'reload schema';
COMMIT;
