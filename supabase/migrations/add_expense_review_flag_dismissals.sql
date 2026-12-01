BEGIN;

CREATE TABLE IF NOT EXISTS public.expense_review_flag_dismissals (
    expense_id uuid NOT NULL REFERENCES public.expenses(id) ON DELETE CASCADE,
    reviewer_id uuid NOT NULL REFERENCES public.profiles(id) ON DELETE CASCADE,
    flag_code text NOT NULL,
    dismissed_at timestamptz NOT NULL DEFAULT now(),
    PRIMARY KEY (expense_id, reviewer_id, flag_code)
);

ALTER TABLE public.expense_review_flag_dismissals ENABLE ROW LEVEL SECURITY;

REVOKE ALL ON public.expense_review_flag_dismissals
    FROM PUBLIC, anon, authenticated, service_role;

GRANT SELECT, INSERT ON public.expense_review_flag_dismissals TO service_role;

COMMIT;