BEGIN;

CREATE FUNCTION public.rems_category_feedback(
    p_actor_id uuid,
    p_suggestion_id uuid,
    p_response text
)
RETURNS jsonb
LANGUAGE plpgsql
SET search_path = ''
AS $$
DECLARE
    previous_response text;
BEGIN
    IF p_response IS NULL OR p_response NOT IN ('accepted', 'dismissed') THEN
        RAISE SQLSTATE 'PT422' USING MESSAGE = 'Invalid feedback response.';
    END IF;

    -- Serialize feedback for this suggestion, including simultaneous clicks.
    PERFORM 1 FROM public.audit_logs
    WHERE id = p_suggestion_id
      AND actor_id = p_actor_id
      AND action = 'ai_category_suggested'
    FOR UPDATE;

    IF NOT FOUND THEN
        RAISE SQLSTATE 'PT404' USING MESSAGE = 'Suggestion not found.';
    END IF;

    SELECT details->>'response' INTO previous_response
    FROM public.audit_logs
    WHERE action = 'ai_category_feedback'
      AND details->>'suggestion_id' = p_suggestion_id::text;

    IF FOUND THEN
        IF previous_response IS DISTINCT FROM p_response THEN
            RAISE SQLSTATE 'PT409' USING MESSAGE = 'Feedback already recorded.';
        END IF;
    ELSE
        INSERT INTO public.audit_logs (actor_id, action, details)
        VALUES (p_actor_id, 'ai_category_feedback', jsonb_build_object(
            'suggestion_id', p_suggestion_id,
            'response', p_response
        ));
    END IF;

    RETURN jsonb_build_object('response', p_response);
END;
$$;

CREATE UNIQUE INDEX audit_category_feedback_suggestion_idx
ON public.audit_logs ((details->>'suggestion_id'))
WHERE action = 'ai_category_feedback';

REVOKE ALL ON FUNCTION public.rems_category_feedback(uuid, uuid, text)
FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.rems_category_feedback(uuid, uuid, text)
TO service_role;

COMMIT;
