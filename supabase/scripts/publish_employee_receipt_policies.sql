BEGIN;

DO $$
DECLARE
  -- Replace NULL with the approved date, for example DATE '2026-12-02'.
  publication_date date := NULL;
  -- Use 'additional-receipt-categories' after approving the three additional excerpts.
  publication_batch text := 'meals-travel';
  policy record;
  document public.policy_documents%ROWTYPE;
BEGIN
  IF publication_date IS NULL THEN
    RAISE EXCEPTION 'Set publication_date to the approved effective date';
  END IF;

  IF publication_batch IS NULL
    OR publication_batch NOT IN ('meals-travel', 'additional-receipt-categories')
  THEN
    RAISE EXCEPTION 'Unknown receipt policy publication batch: %', publication_batch;
  END IF;

  FOR policy IN
    SELECT * FROM (VALUES
      (
        'meals-travel',
        'meals',
        'rems-employee-meal-receipts',
        'REMS Employee Meal Receipt Policy',
        'REMS Admin Dashboard · Employee · Meals',
        'Meal receipts',
        'Receipts are required for meal reimbursements.'
      ),
      (
        'meals-travel',
        'travel',
        'rems-employee-travel-receipts',
        'REMS Employee Travel Receipt Policy',
        'REMS Admin Dashboard · Employee · Travel',
        'Travel receipts',
        'Receipts are required for travel reimbursements.'
      ),
      (
        'additional-receipt-categories',
        'equipment',
        'rems-employee-equipment-receipts',
        'REMS Employee Equipment Receipt Policy',
        'REMS Admin Dashboard · Employee · Equipment',
        'Equipment receipts',
        'Receipts are required for equipment reimbursements.'
      ),
      (
        'additional-receipt-categories',
        'office supplies',
        'rems-employee-office-supplies-receipts',
        'REMS Employee Office Supplies Receipt Policy',
        'REMS Admin Dashboard · Employee · Office Supplies',
        'Office supplies receipts',
        'Receipts are required for office supplies reimbursements.'
      ),
      (
        'additional-receipt-categories',
        'transportation',
        'rems-employee-transportation-receipts',
        'REMS Employee Transportation Receipt Policy',
        'REMS Admin Dashboard · Employee · Transportation',
        'Transportation receipts',
        'Receipts are required for transportation reimbursements.'
      )
    ) AS approved(batch, category, policy_key, title, source_reference, heading, excerpt)
    WHERE approved.batch = publication_batch
  LOOP
    IF NOT EXISTS (
      SELECT 1
      FROM public.policies AS rule
      WHERE rule.active
        AND rule.role = 'employee'
        AND lower(rule.category) = policy.category
        AND rule.receipt_required IS TRUE
    ) THEN
      RAISE EXCEPTION 'Active employee rule does not require receipts for %',
        policy.category;
    END IF;

    SELECT d.* INTO document
    FROM public.policy_documents AS d
    WHERE d.policy_key = policy.policy_key AND d.version = '1';

    IF FOUND THEN
      IF document.title IS DISTINCT FROM policy.title
        OR document.source_reference IS DISTINCT FROM policy.source_reference
        OR document.effective_from IS DISTINCT FROM publication_date
        OR document.approved_at IS NULL
        OR document.approved_at > now()
        OR document.allowed_roles IS DISTINCT FROM ARRAY['employee']
        OR NOT EXISTS (
          SELECT 1
          FROM public.policy_passages AS p
          WHERE p.document_id = document.id
            AND p.position = 1
            AND p.section_heading = policy.heading
            AND p.excerpt = policy.excerpt
        )
      THEN
        RAISE EXCEPTION 'Existing version 1 differs for %', policy.policy_key;
      END IF;

      CONTINUE;
    END IF;

    IF EXISTS (
      SELECT 1
      FROM public.policy_documents AS d
      WHERE d.policy_key = policy.policy_key
    ) THEN
      RAISE EXCEPTION 'Policy % already has a version history', policy.policy_key;
    END IF;

    INSERT INTO public.policy_documents (
      policy_key, title, version, source_reference,
      effective_from, approved_at, allowed_roles
    )
    VALUES (
      policy.policy_key, policy.title, '1', policy.source_reference,
      publication_date, now(), ARRAY['employee']
    )
    RETURNING * INTO document;

    INSERT INTO public.policy_passages (
      document_id, position, section_heading, excerpt
    )
    VALUES (document.id, 1, policy.heading, policy.excerpt);
  END LOOP;
END;
$$;

COMMIT;
