BEGIN;

-- Shared queues depend on current roles and always exclude self-review.
CREATE FUNCTION private.rems_can_review(p_reviewer_id uuid, p_submitter_id uuid)
RETURNS boolean LANGUAGE sql STABLE SET search_path = '' AS $$
  SELECT p_reviewer_id IS DISTINCT FROM p_submitter_id AND EXISTS (
    SELECT 1
    FROM public.profiles reviewer
    JOIN public.profiles submitter ON submitter.id = p_submitter_id
    WHERE reviewer.id = p_reviewer_id
      AND (reviewer.role = 'admin' OR (reviewer.role = 'manager' AND submitter.role = 'employee'))
  );
$$;

CREATE FUNCTION private.rems_require_reviewer(p_reviewer_id uuid)
RETURNS void LANGUAGE plpgsql STABLE SET search_path = '' AS $$
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM public.profiles WHERE id = p_reviewer_id AND role IN ('manager', 'admin')
  ) THEN
    RAISE SQLSTATE 'PT403' USING MESSAGE = 'Reviewer access is required.';
  END IF;
END;
$$;

-- The browser can check its own access only. Trusted backend functions use the shared role rule.
CREATE FUNCTION private.rems_can_read_review_expense(p_submitter_id uuid)
RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT private.rems_can_review((SELECT auth.uid()), p_submitter_id);
$$;

REVOKE ALL ON FUNCTION private.rems_can_review(uuid, uuid), private.rems_require_reviewer(uuid),
  private.rems_can_read_review_expense(uuid) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION private.rems_can_read_review_expense(uuid) TO authenticated;

ALTER POLICY expenses_select ON public.expenses
USING (employee_id = (SELECT auth.uid()) OR private.rems_can_read_review_expense(employee_id));

ALTER POLICY receipts_select ON public.receipts
USING (EXISTS (SELECT 1 FROM public.expenses e WHERE e.id = expense_id));

ALTER POLICY approvals_select ON public.approvals
USING (EXISTS (SELECT 1 FROM public.expenses e WHERE e.id = expense_id));

CREATE FUNCTION public.rems_reviewable_expense(p_reviewer_id uuid, p_expense_id uuid)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  result jsonb;
BEGIN
  PERFORM private.rems_require_reviewer(p_reviewer_id);
  SELECT jsonb_build_object(
    'id', e.id, 'employee_id', e.employee_id, 'category', e.category,
    'amount', e.amount::text, 'currency', e.currency, 'expense_date', e.expense_date,
    'possible_duplicate', e.possible_duplicate, 'created_at', e.created_at,
    'receipts', coalesce((
      SELECT jsonb_agg(jsonb_build_object(
        'id', r.id, 'original_name', r.original_name,
        'storage_path', r.storage_path, 'content_type', r.content_type
      ) ORDER BY r.uploaded_at, r.id)
      FROM public.receipts r WHERE r.expense_id = e.id
    ), '[]')
  ) INTO result
  FROM public.expenses e
  WHERE e.id = p_expense_id AND private.rems_can_review(p_reviewer_id, e.employee_id);
  IF NOT FOUND THEN
    RAISE SQLSTATE 'PT404' USING MESSAGE = 'Expense not found for this reviewer.';
  END IF;
  RETURN result;
END;
$$;

REVOKE ALL ON FUNCTION public.rems_reviewable_expense(uuid, uuid) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.rems_reviewable_expense(uuid, uuid) TO service_role;

CREATE FUNCTION public.rems_reviewable_receipt(p_reviewer_id uuid, p_receipt_id uuid)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  result jsonb;
BEGIN
  PERFORM private.rems_require_reviewer(p_reviewer_id);
  SELECT jsonb_build_object('storage_path', r.storage_path, 'content_type', r.content_type)
  INTO result
  FROM public.receipts r JOIN public.expenses e ON e.id = r.expense_id
  WHERE r.id = p_receipt_id AND private.rems_can_review(p_reviewer_id, e.employee_id);
  IF NOT FOUND THEN
    RAISE SQLSTATE 'PT404' USING MESSAGE = 'Receipt not found for this reviewer.';
  END IF;
  RETURN result;
END;
$$;

REVOKE ALL ON FUNCTION public.rems_reviewable_receipt(uuid, uuid) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.rems_reviewable_receipt(uuid, uuid) TO service_role;

CREATE OR REPLACE FUNCTION public.rems_submit_expense(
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
    id, employee_id, amount, currency, category,
    expense_date, description, possible_duplicate
  ) VALUES (
    p_expense_id, p_employee_id, p_amount, p_currency, p_category,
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

CREATE OR REPLACE FUNCTION public.rems_review_expense(
  p_reviewer_id uuid, p_expense_id uuid, p_decision text, p_reason text
)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  expense public.expenses%ROWTYPE;
  review public.approvals%ROWTYPE;
BEGIN
  PERFORM private.rems_lock_workflow(false);
  PERFORM private.rems_require_reviewer(p_reviewer_id);

  SELECT * INTO expense FROM public.expenses WHERE id = p_expense_id FOR UPDATE;
  IF NOT FOUND THEN
    RAISE SQLSTATE 'PT404' USING MESSAGE = 'Expense not found.';
  END IF;
  IF NOT private.rems_can_review(p_reviewer_id, expense.employee_id) THEN
    RAISE SQLSTATE 'PT403' USING MESSAGE = 'You cannot review this expense.';
  END IF;
  IF expense.status <> 'pending' THEN
    RAISE SQLSTATE 'PT409' USING MESSAGE = 'This expense has already been reviewed.';
  END IF;

  -- An unfinished decision can be retried by its reviewer while they remain eligible.
  -- Keep an ineligible reviewer's legacy record and let the shared queue resolve the expense.
  SELECT * INTO review FROM public.approvals WHERE expense_id = p_expense_id
  ORDER BY decided_at, id LIMIT 1;
  IF FOUND AND EXISTS (SELECT 1 FROM public.approvals WHERE expense_id = p_expense_id AND id <> review.id) THEN
    RAISE SQLSTATE 'PT409' USING MESSAGE = 'This expense has multiple existing approval records.';
  END IF;
  IF review.id IS NOT NULL AND private.rems_can_review(review.reviewer_id, expense.employee_id) THEN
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

CREATE OR REPLACE FUNCTION public.rems_decide_expense_review(
  p_reviewer_id uuid, p_expense_id uuid, p_decision text, p_reason text
)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  expense public.expenses%ROWTYPE;
  existing_decision text;
  decision_note text := nullif(regexp_replace(p_reason, '^[[:space:]]+|[[:space:]]+$', '', 'g'), '');
  decision_time timestamptz;
  resulting_status text := 'rejected';
BEGIN
  PERFORM private.rems_lock_workflow(false);
  PERFORM private.rems_require_reviewer(p_reviewer_id);

  SELECT * INTO expense FROM public.expenses WHERE id = p_expense_id FOR UPDATE;
  IF NOT FOUND THEN
    RAISE SQLSTATE 'PT404' USING MESSAGE = 'Review request not found.';
  END IF;
  IF NOT private.rems_can_review(p_reviewer_id, expense.employee_id) THEN
    RAISE SQLSTATE 'PT403' USING MESSAGE = 'You cannot decide the review for this expense.';
  END IF;
  SELECT decision INTO existing_decision
  FROM private.expense_review_requests WHERE expense_id = p_expense_id;
  IF NOT FOUND THEN
    RAISE SQLSTATE 'PT404' USING MESSAGE = 'Review request not found.';
  END IF;
  IF existing_decision IS NOT NULL THEN
    RAISE SQLSTATE 'PT409' USING MESSAGE = 'This review request has already been decided.';
  END IF;
  IF p_decision IS NULL OR p_decision NOT IN ('approved', 'denied') THEN
    RAISE SQLSTATE 'PT422' USING MESSAGE = 'Choose an approval or denial.';
  END IF;
  IF p_decision = 'denied' AND decision_note IS NULL THEN
    RAISE SQLSTATE 'PT422' USING MESSAGE = 'A denial reason is required.';
  END IF;
  IF char_length(decision_note) > 1000 THEN
    RAISE SQLSTATE 'PT422' USING MESSAGE = 'Enter a decision reason of up to 1,000 characters.';
  END IF;
  IF expense.status <> 'rejected' THEN
    RAISE SQLSTATE 'PT409' USING MESSAGE = 'This expense is no longer eligible for a review decision.';
  END IF;

  decision_time := clock_timestamp();
  UPDATE private.expense_review_requests
  SET decision = p_decision, decision_reason = decision_note, decided_by = p_reviewer_id, decided_at = decision_time
  WHERE expense_id = p_expense_id AND decision IS NULL;
  IF NOT FOUND THEN
    RAISE SQLSTATE 'PT409' USING MESSAGE = 'This review request has already been decided.';
  END IF;

  IF p_decision = 'approved' THEN
    resulting_status := 'approved';
    UPDATE public.expenses SET status = resulting_status, updated_at = decision_time WHERE id = p_expense_id;
    INSERT INTO public.approvals (expense_id, reviewer_id, decision, reason, decided_at)
    VALUES (p_expense_id, p_reviewer_id, resulting_status, decision_note, decision_time);
  END IF;

  INSERT INTO public.audit_logs (expense_id, actor_id, action, details, created_at)
  VALUES (p_expense_id, p_reviewer_id, 'expense_review_' || p_decision,
    jsonb_build_object('previous_status', expense.status, 'status', resulting_status), decision_time);

  RETURN jsonb_build_object(
    'expense_id', p_expense_id, 'decision', p_decision, 'decision_reason', decision_note,
    'decided_at', decision_time, 'expense_status', resulting_status
  );
END;
$$;

CREATE OR REPLACE FUNCTION public.rems_expense_review_queue(p_actor_id uuid, p_offset integer, p_limit integer)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM private.rems_require_reviewer(p_actor_id);

  RETURN (
    WITH matching AS (
      SELECT e.id AS expense_id, e.category, e.amount::text AS amount, e.currency, e.expense_date,
             request.reason, request.created_at, request.decision, request.decision_reason, request.decided_at,
             request.decision IS NULL AND e.status = 'rejected' AS can_decide,
             nullif(btrim(decider.full_name), '') AS decided_by_name,
             nullif(btrim(employee.full_name), '') AS employee_name
      FROM private.expense_review_requests request
      JOIN public.expenses e ON e.id = request.expense_id
      JOIN public.profiles employee ON employee.id = e.employee_id
      LEFT JOIN public.profiles decider ON decider.id = request.decided_by
      WHERE private.rems_can_review(p_actor_id, e.employee_id)
    ), page AS (
      SELECT * FROM matching
      ORDER BY (decision IS NULL) DESC, created_at DESC, expense_id DESC
      OFFSET p_offset LIMIT p_limit
    )
    SELECT jsonb_build_object(
      'review_requests', coalesce((
        SELECT jsonb_agg(to_jsonb(page) || jsonb_build_object(
          'rejection_reason', private.rems_rejection_reason(page.expense_id)
        ) ORDER BY (decision IS NULL) DESC, created_at DESC, expense_id DESC)
        FROM page
      ), '[]'),
      'total', (SELECT count(*) FROM matching)
    )
  );
END;
$$;

CREATE OR REPLACE FUNCTION public.rems_admin_change_role(p_actor_id uuid, p_target_id uuid, p_role text)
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
  IF EXISTS (
    SELECT 1
    FROM public.approvals a JOIN public.expenses e ON e.id = a.expense_id
    JOIN public.profiles submitter ON submitter.id = e.employee_id
    WHERE a.reviewer_id = p_target_id AND e.status = 'pending'
      AND NOT (p_role = 'admin' OR (p_role = 'manager' AND submitter.role = 'employee'))
  ) THEN
    RAISE SQLSTATE 'PT409' USING MESSAGE = 'Resolve this reviewer''s unfinished decisions before changing their role.';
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

NOTIFY pgrst, 'reload schema';
COMMIT;
