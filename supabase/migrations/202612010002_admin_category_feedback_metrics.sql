BEGIN;

CREATE FUNCTION public.rems_admin_category_feedback_metrics(p_actor_id uuid)
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY INVOKER
SET search_path = ''
AS $$
BEGIN
    IF NOT EXISTS (
        SELECT 1
        FROM public.profiles
        WHERE id = p_actor_id AND role = 'admin'
    ) THEN
        RAISE EXCEPTION USING
            ERRCODE = 'PT403',
            MESSAGE = 'Administrator access is required.';
    END IF;

    RETURN (
        SELECT jsonb_build_object(
            'issued', count(*) FILTER (
                WHERE action = 'ai_category_suggested'
            ),
            'accepted', count(*) FILTER (
                WHERE action = 'ai_category_feedback'
                  AND details->>'response' = 'accepted'
            ),
            'dismissed', count(*) FILTER (
                WHERE action = 'ai_category_feedback'
                  AND details->>'response' = 'dismissed'
            )
        )
        FROM public.audit_logs
        WHERE action IN ('ai_category_suggested', 'ai_category_feedback')
    );
END;
$$;

REVOKE ALL ON FUNCTION public.rems_admin_category_feedback_metrics(uuid)
    FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.rems_admin_category_feedback_metrics(uuid)
    TO service_role;

COMMIT;
