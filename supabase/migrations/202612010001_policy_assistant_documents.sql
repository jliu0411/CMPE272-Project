BEGIN;

CREATE TABLE public.policy_documents (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  policy_key text NOT NULL CHECK (btrim(policy_key) <> ''),
  title text NOT NULL CHECK (btrim(title) <> ''),
  version text NOT NULL CHECK (btrim(version) <> ''),
  source_reference text NOT NULL CHECK (btrim(source_reference) <> ''),
  effective_from date NOT NULL,
  effective_until date,
  approved_at timestamptz,
  allowed_roles text[] NOT NULL,
  UNIQUE (policy_key, version),
  CHECK (effective_until IS NULL OR effective_until > effective_from),
  CHECK (
    cardinality(allowed_roles) > 0
    AND allowed_roles <@ ARRAY['employee', 'manager', 'admin']::text[]
  )
);

CREATE TABLE public.policy_passages (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  document_id uuid NOT NULL REFERENCES public.policy_documents(id),
  position integer NOT NULL CHECK (position > 0),
  section_heading text NOT NULL CHECK (btrim(section_heading) <> ''),
  excerpt text NOT NULL CHECK (btrim(excerpt) <> ''),
  UNIQUE (document_id, position)
);

ALTER TABLE public.policy_documents ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.policy_passages ENABLE ROW LEVEL SECURITY;

REVOKE ALL ON public.policy_documents, public.policy_passages
  FROM PUBLIC, anon, authenticated;
GRANT SELECT ON public.policy_documents, public.policy_passages
  TO authenticated;

CREATE POLICY approved_policy_documents_select
  ON public.policy_documents FOR SELECT TO authenticated
  USING (
    approved_at <= now()
    AND effective_from <= current_date
    AND (SELECT private.app_role()) = ANY (allowed_roles)
  );

CREATE POLICY authorized_policy_passages_select
  ON public.policy_passages FOR SELECT TO authenticated
  USING (
    EXISTS (
      SELECT 1
      FROM public.policy_documents AS document
      WHERE document.id = policy_passages.document_id
    )
  );

COMMIT;