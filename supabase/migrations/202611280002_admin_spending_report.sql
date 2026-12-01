BEGIN;

CREATE INDEX expenses_expense_date_idx ON public.expenses (expense_date);

CREATE FUNCTION public.rems_admin_spending_report(
  p_actor_id uuid, p_start_date date, p_end_date date
)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM private.rems_require_admin(p_actor_id);
  IF p_start_date > p_end_date THEN
    RAISE SQLSTATE 'PT422' USING MESSAGE = 'Start date must be on or before end date.';
  END IF;

  RETURN (
    WITH scoped AS (
      SELECT currency, amount, status, category, lower(category) AS category_key,
             date_trunc('month', expense_date::timestamp)::date AS month
      FROM public.expenses
      WHERE (p_start_date IS NULL OR expense_date >= p_start_date)
        AND (p_end_date IS NULL OR expense_date <= p_end_date)
    ), breakdowns AS (
      SELECT currency, month,
             CASE WHEN grouping(category_key) = 0 THEN min(category) END AS category,
             count(*) AS expense_count, sum(amount)::text AS total_amount,
             coalesce(sum(amount) FILTER (WHERE status = 'approved'), 0.00)::text AS approved_amount,
             coalesce(sum(amount) FILTER (WHERE status = 'pending'), 0.00)::text AS pending_amount,
             coalesce(sum(amount) FILTER (WHERE status = 'rejected'), 0.00)::text AS rejected_amount
      FROM scoped
      GROUP BY GROUPING SETS ((currency), (currency, category_key), (currency, month))
    )
    SELECT jsonb_build_object(
      'totals', coalesce(jsonb_agg(to_jsonb(breakdowns) - 'category' - 'month' ORDER BY currency)
        FILTER (WHERE category IS NULL AND month IS NULL), '[]'),
      'by_category', coalesce(jsonb_agg(to_jsonb(breakdowns) - 'month' ORDER BY lower(category), currency)
        FILTER (WHERE category IS NOT NULL), '[]'),
      'by_month', coalesce(jsonb_agg(to_jsonb(breakdowns) - 'category' ORDER BY month DESC, currency)
        FILTER (WHERE month IS NOT NULL), '[]')
    )
    FROM breakdowns
  );
END;
$$;

REVOKE ALL ON FUNCTION public.rems_admin_spending_report(uuid, date, date) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.rems_admin_spending_report(uuid, date, date) TO service_role;

NOTIFY pgrst, 'reload schema';
COMMIT;
