import { useAdminData } from './adminData';

export default function CategoryFeedbackMetrics({ revision }) {
  const { data, loading, error } = useAdminData(
    '/category-feedback-metrics', undefined, revision
  );

  if (loading) return <p role="status">Loading category feedback…</p>;
  if (error || !data) return <p role="alert">Category feedback is unavailable. Use Refresh to try again.</p>;

  const { issued, accepted, dismissed } = data;
  const responses = accepted + dismissed;

  return (
    <section className="admin-panel" aria-labelledby="category-feedback-title">
      <h2 id="category-feedback-title">AI category suggestion feedback</h2>
      <dl>
        <dt>Suggestions issued</dt>
        <dd>{issued}</dd>
        <dt>Accepted</dt>
        <dd>{accepted}</dd>
        <dt>Dismissed</dt>
        <dd>{dismissed}</dd>
      </dl>
      <p>
        {responses === 0
          ? 'No employee feedback yet.'
          : `${Math.round(100 * accepted / responses)}% of employee responses accepted the suggestion.`}
      </p>
    </section>
  );
}
