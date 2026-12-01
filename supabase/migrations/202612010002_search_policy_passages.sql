BEGIN;

CREATE FUNCTION public.rems_search_policy_passages(
  p_query text,
  p_as_of date DEFAULT CURRENT_DATE
)
RETURNS TABLE (
  passage_id uuid,
  title text,
  version text,
  source_reference text,
  section_heading text,
  excerpt text
)
LANGUAGE sql
STABLE
SECURITY INVOKER
SET search_path = ''
AS $$
  WITH search_query AS (
    SELECT websearch_to_tsquery('english', left(p_query, 500)) AS terms
  ),
  eligible_documents AS (
    SELECT document.*,
           count(*) OVER (PARTITION BY document.policy_key) AS version_count
    FROM public.policy_documents AS document
    WHERE document.effective_from <= p_as_of
      AND (
        document.effective_until IS NULL
        OR p_as_of < document.effective_until
      )
  )
  SELECT passage.id, document.title, document.version,
         document.source_reference, passage.section_heading, passage.excerpt
  FROM eligible_documents AS document
  JOIN public.policy_passages AS passage ON passage.document_id = document.id
  CROSS JOIN search_query AS query
  CROSS JOIN LATERAL (
    SELECT to_tsvector(
      'english', passage.section_heading || ' ' || passage.excerpt
    ) AS searchable_text
  ) AS passage_search
  WHERE document.version_count = 1
    AND passage_search.searchable_text @@ query.terms
  ORDER BY ts_rank(passage_search.searchable_text, query.terms) DESC,
           passage.id
  LIMIT 5;
$$;

REVOKE EXECUTE ON FUNCTION public.rems_search_policy_passages(text, date)
  FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.rems_search_policy_passages(text, date)
  TO authenticated;

COMMIT;