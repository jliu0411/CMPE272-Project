BEGIN;

CREATE OR REPLACE FUNCTION public.rems_admin_change_manager(p_actor_id uuid, p_target_id uuid, p_manager_id uuid)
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
  WITH moving AS (
    SELECT id, assigned_manager_id AS previous_manager_id
    FROM public.expenses
    WHERE employee_id = p_target_id AND status = 'pending'
      AND assigned_manager_id IS DISTINCT FROM p_manager_id
    FOR UPDATE
  ), updated AS (
    UPDATE public.expenses e SET assigned_manager_id = p_manager_id, updated_at = now()
    FROM moving WHERE e.id = moving.id
    RETURNING e.id, moving.previous_manager_id
  )
  INSERT INTO public.audit_logs (expense_id, actor_id, action, details)
  SELECT id, p_actor_id, 'expense_reassigned', jsonb_build_object(
    'previous_manager_id', previous_manager_id, 'manager_id', p_manager_id
  )
  FROM updated;
  GET DIAGNOSTICS moved = ROW_COUNT;
  INSERT INTO public.audit_logs (actor_id, action, details)
  VALUES (p_actor_id, 'user_manager_changed', jsonb_build_object(
    'target_id', p_target_id, 'previous', jsonb_build_object('manager_id', old_manager_id),
    'updated', jsonb_build_object('manager_id', p_manager_id), 'pending_moved', moved
  ));
  RETURN jsonb_build_object('id', p_target_id, 'manager_id', p_manager_id, 'pending_moved', moved);
END;
$$;

CREATE FUNCTION public.rems_admin_expense_audit_history(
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
        AND action IN ('expense_submitted', 'expense_approved', 'expense_rejected', 'expense_reassigned')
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

REVOKE ALL ON FUNCTION public.rems_admin_expense_audit_history(uuid, uuid, integer, integer)
  FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.rems_admin_expense_audit_history(uuid, uuid, integer, integer) TO service_role;

NOTIFY pgrst, 'reload schema';
COMMIT;
