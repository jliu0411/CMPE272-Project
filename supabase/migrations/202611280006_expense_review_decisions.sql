BEGIN;

ALTER TABLE private.expense_review_requests
  ADD COLUMN decision text CHECK (decision IN ('approved', 'denied')),
  ADD COLUMN decision_reason text CHECK (char_length(decision_reason) BETWEEN 1 AND 1000 AND decision_reason ~ '[^[:space:]]'),
  ADD COLUMN decided_by uuid REFERENCES public.profiles(id),
  ADD COLUMN decided_at timestamptz,
  ADD CONSTRAINT expense_review_decision_fields CHECK (
    (decision IS NULL AND decision_reason IS NULL AND decided_by IS NULL AND decided_at IS NULL)
    OR (decision IS NOT NULL AND decided_by IS NOT NULL AND decided_at IS NOT NULL
        AND (decision <> 'denied' OR decision_reason IS NOT NULL))
  );

CREATE FUNCTION public.rems_decide_expense_review(
  p_reviewer_id uuid, p_expense_id uuid, p_decision text, p_reason text
)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  reviewer_role text;
  expense public.expenses%ROWTYPE;
  existing_decision text;
  decision_note text := nullif(regexp_replace(p_reason, '^[[:space:]]+|[[:space:]]+$', '', 'g'), '');
  decision_time timestamptz;
  resulting_status text := 'rejected';
BEGIN
  PERFORM private.rems_lock_workflow(false);
  SELECT role INTO reviewer_role FROM public.profiles WHERE id = p_reviewer_id;
  IF reviewer_role IS NULL OR reviewer_role NOT IN ('manager', 'admin') THEN
    RAISE SQLSTATE 'PT403' USING MESSAGE = 'Reviewer access is required.';
  END IF;

  SELECT * INTO expense FROM public.expenses WHERE id = p_expense_id FOR UPDATE;
  IF NOT FOUND THEN
    RAISE SQLSTATE 'PT404' USING MESSAGE = 'Review request not found.';
  END IF;
  IF expense.employee_id = p_reviewer_id OR (
    reviewer_role = 'manager' AND expense.assigned_manager_id IS DISTINCT FROM p_reviewer_id
  ) THEN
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

REVOKE ALL ON FUNCTION public.rems_decide_expense_review(uuid, uuid, text, text) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.rems_decide_expense_review(uuid, uuid, text, text) TO service_role;

CREATE OR REPLACE FUNCTION public.rems_employee_expense_history(p_actor_id uuid)
RETURNS jsonb LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  WITH expenses AS (
    SELECT id, amount, currency, category, expense_date, description, status, created_at
    FROM public.expenses
    WHERE employee_id = p_actor_id
    ORDER BY created_at DESC, id DESC
    LIMIT 100
  )
  SELECT jsonb_build_object('expenses', coalesce(jsonb_agg(
    to_jsonb(expenses) || jsonb_build_object(
      'rejection_reason', CASE WHEN expenses.status = 'rejected' OR request.expense_id IS NOT NULL
        THEN private.rems_rejection_reason(expenses.id) END,
      'review_request', CASE WHEN request.expense_id IS NOT NULL THEN jsonb_build_object(
        'reason', request.reason, 'created_at', request.created_at,
        'decision', request.decision, 'decision_reason', request.decision_reason, 'decided_at', request.decided_at
      ) END
    ) ORDER BY expenses.created_at DESC, expenses.id DESC
  ), '[]'))
  FROM expenses
  LEFT JOIN private.expense_review_requests request ON request.expense_id = expenses.id;
$$;

CREATE OR REPLACE FUNCTION public.rems_expense_review_queue(p_actor_id uuid, p_offset integer, p_limit integer)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  reviewer_role text;
BEGIN
  SELECT role INTO reviewer_role FROM public.profiles WHERE id = p_actor_id;
  IF reviewer_role IS NULL OR reviewer_role NOT IN ('manager', 'admin') THEN
    RAISE SQLSTATE 'PT403' USING MESSAGE = 'Reviewer access is required.';
  END IF;

  RETURN (
    WITH matching AS (
      SELECT e.id AS expense_id, e.category, e.amount::text AS amount, e.currency, e.expense_date,
             request.reason, request.created_at, request.decision, request.decision_reason, request.decided_at,
             request.decision IS NULL AND e.status = 'rejected' AND e.employee_id <> p_actor_id AS can_decide,
             nullif(btrim(decider.full_name), '') AS decided_by_name,
             nullif(btrim(employee.full_name), '') AS employee_name,
             e.assigned_manager_id, nullif(btrim(manager.full_name), '') AS manager_name
      FROM private.expense_review_requests request
      JOIN public.expenses e ON e.id = request.expense_id
      JOIN public.profiles employee ON employee.id = e.employee_id
      LEFT JOIN public.profiles manager ON manager.id = e.assigned_manager_id
      LEFT JOIN public.profiles decider ON decider.id = request.decided_by
      WHERE reviewer_role = 'admin' OR e.assigned_manager_id = p_actor_id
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

CREATE OR REPLACE FUNCTION public.rems_admin_expense_audit_history(
  p_actor_id uuid, p_expense_id uuid, p_offset integer, p_limit integer
)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM private.rems_require_admin(p_actor_id);
  IF NOT EXISTS (SELECT 1 FROM public.expenses WHERE id = p_expense_id) THEN
    RAISE SQLSTATE 'PT404' USING MESSAGE = 'Expense not found.';
  END IF;

  RETURN (
    WITH matching AS (
      SELECT id, expense_id, actor_id, action, created_at, details
      FROM public.audit_logs
      WHERE expense_id = p_expense_id
        AND action IN (
          'expense_submitted', 'expense_approved', 'expense_rejected', 'expense_reassigned',
          'expense_review_requested', 'expense_review_approved', 'expense_review_denied'
        )
    ), page AS (
      SELECT * FROM matching ORDER BY created_at DESC, id DESC OFFSET p_offset LIMIT p_limit
    )
    SELECT jsonb_build_object(
      'events', coalesce((
        SELECT jsonb_agg(jsonb_build_object(
          'id', event.id, 'expense_id', event.expense_id, 'action', event.action,
          'actor_id', event.actor_id, 'actor_name', nullif(btrim(actor.full_name), ''),
          'created_at', event.created_at,
          'assignment', CASE WHEN event.action = 'expense_reassigned' THEN jsonb_build_object(
            'previous_manager_id', event.details->'previous_manager_id',
            'previous_manager_name', nullif(btrim(previous_manager.full_name), ''),
            'manager_id', event.details->'manager_id',
            'manager_name', nullif(btrim(manager.full_name), '')
          ) END
        ) ORDER BY event.created_at DESC, event.id DESC)
        FROM page event
        LEFT JOIN public.profiles actor ON actor.id = event.actor_id
        LEFT JOIN public.profiles previous_manager ON event.action = 'expense_reassigned'
          AND previous_manager.id::text = (event.details->>'previous_manager_id')
        LEFT JOIN public.profiles manager ON event.action = 'expense_reassigned'
          AND manager.id::text = (event.details->>'manager_id')
      ), '[]'),
      'total', (SELECT count(*) FROM matching)
    )
  );
END;
$$;

NOTIFY pgrst, 'reload schema';
COMMIT;
