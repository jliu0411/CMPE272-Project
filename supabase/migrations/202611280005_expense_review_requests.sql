BEGIN;

CREATE TABLE private.expense_review_requests (
  expense_id uuid PRIMARY KEY REFERENCES public.expenses(id),
  reason text NOT NULL CHECK (char_length(reason) <= 1000 AND reason ~ '[^[:space:]]'),
  created_at timestamptz NOT NULL DEFAULT now()
);

ALTER TABLE private.expense_review_requests ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON TABLE private.expense_review_requests FROM PUBLIC, anon, authenticated;

CREATE FUNCTION private.rems_rejection_reason(p_expense_id uuid)
RETURNS text LANGUAGE sql STABLE SET search_path = '' AS $$
  SELECT reason
  FROM public.approvals
  WHERE expense_id = p_expense_id AND decision = 'rejected'
  ORDER BY decided_at DESC, id DESC
  LIMIT 1;
$$;

REVOKE ALL ON FUNCTION private.rems_rejection_reason(uuid) FROM PUBLIC, anon, authenticated;

CREATE FUNCTION public.rems_request_expense_review(p_actor_id uuid, p_expense_id uuid, p_reason text)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  expense_status text;
  review_reason text := regexp_replace(p_reason, '^[[:space:]]+|[[:space:]]+$', '', 'g');
  requested_at timestamptz;
BEGIN
  SELECT status INTO expense_status FROM public.expenses
  WHERE id = p_expense_id AND employee_id = p_actor_id
  FOR UPDATE;
  IF NOT FOUND THEN
    RAISE SQLSTATE 'PT404' USING MESSAGE = 'Expense not found.';
  END IF;
  IF expense_status <> 'rejected' THEN
    RAISE SQLSTATE 'PT409' USING MESSAGE = 'Only rejected expenses can be submitted for review.';
  END IF;
  IF review_reason IS NULL OR char_length(review_reason) NOT BETWEEN 1 AND 1000 THEN
    RAISE SQLSTATE 'PT422' USING MESSAGE = 'Enter a review reason between 1 and 1,000 characters.';
  END IF;

  INSERT INTO private.expense_review_requests (expense_id, reason)
  VALUES (p_expense_id, review_reason)
  ON CONFLICT (expense_id) DO NOTHING
  RETURNING created_at INTO requested_at;
  IF NOT FOUND THEN
    RAISE SQLSTATE 'PT409' USING MESSAGE = 'A review has already been requested for this expense.';
  END IF;

  INSERT INTO public.audit_logs (expense_id, actor_id, action, created_at)
  VALUES (p_expense_id, p_actor_id, 'expense_review_requested', requested_at);

  RETURN jsonb_build_object('expense_id', p_expense_id, 'reason', review_reason, 'created_at', requested_at);
END;
$$;

CREATE FUNCTION public.rems_employee_expense_history(p_actor_id uuid)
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
      'rejection_reason', CASE WHEN expenses.status = 'rejected' THEN private.rems_rejection_reason(expenses.id) END,
      'review_request', CASE WHEN request.expense_id IS NOT NULL THEN jsonb_build_object(
        'reason', request.reason, 'created_at', request.created_at
      ) END
    ) ORDER BY expenses.created_at DESC, expenses.id DESC
  ), '[]'))
  FROM expenses
  LEFT JOIN private.expense_review_requests request ON request.expense_id = expenses.id;
$$;

CREATE FUNCTION public.rems_expense_review_queue(p_actor_id uuid, p_offset integer, p_limit integer)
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
             request.reason, request.created_at,
             nullif(btrim(employee.full_name), '') AS employee_name,
             e.assigned_manager_id, nullif(btrim(manager.full_name), '') AS manager_name
      FROM private.expense_review_requests request
      JOIN public.expenses e ON e.id = request.expense_id
      JOIN public.profiles employee ON employee.id = e.employee_id
      LEFT JOIN public.profiles manager ON manager.id = e.assigned_manager_id
      WHERE e.status = 'rejected' AND (reviewer_role = 'admin' OR e.assigned_manager_id = p_actor_id)
    ), page AS (
      SELECT * FROM matching ORDER BY created_at DESC, expense_id DESC OFFSET p_offset LIMIT p_limit
    )
    SELECT jsonb_build_object(
      'review_requests', coalesce((
        SELECT jsonb_agg(to_jsonb(page) || jsonb_build_object(
          'rejection_reason', private.rems_rejection_reason(page.expense_id)
        ) ORDER BY created_at DESC, expense_id DESC)
        FROM page
      ), '[]'),
      'total', (SELECT count(*) FROM matching)
    )
  );
END;
$$;

REVOKE ALL ON FUNCTION public.rems_request_expense_review(uuid, uuid, text),
  public.rems_employee_expense_history(uuid), public.rems_expense_review_queue(uuid, integer, integer)
  FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.rems_request_expense_review(uuid, uuid, text),
  public.rems_employee_expense_history(uuid), public.rems_expense_review_queue(uuid, integer, integer)
  TO service_role;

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
        AND action IN ('expense_submitted', 'expense_approved', 'expense_rejected', 'expense_reassigned', 'expense_review_requested')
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
