import { useState } from 'react';
import { supabase } from '../services/supabase';

export default function ApprovalSummary({ expenseId }) {
  const [summary, setSummary] = useState(null);
  const [loading, setLoading] = useState(false);
  const [error, setError] = useState('');
  const [dismissingCode, setDismissingCode] = useState(null);
  const [dismissError, setDismissError] = useState('');
  const api = import.meta.env.VITE_API_URL || 'http://localhost:8000';

  async function loadSummary() {
    setLoading(true);
    setError('');
    setDismissError('');
    try {
      const { data } = await supabase.auth.getSession();
      const token = data.session?.access_token;
      if (!token) throw new Error('Please sign in again.');

      const response = await fetch(`${api}/expenses/${expenseId}/approval-summary`, {
        headers: { Authorization: `Bearer ${token}` },
      });
      if (!response.ok) {
        throw new Error(`Unable to load the summary (${response.status}).`);
      }
      setSummary(await response.json());
    } catch (err) {
      setError(err.message || 'Unable to load the summary.');
    } finally {
      setLoading(false);
    }
  }

  async function dismissFlag(code) {
    setDismissingCode(code);
    setDismissError('');
    try {
      const { data } = await supabase.auth.getSession();
      const token = data.session?.access_token;
      if (!token) throw new Error('Please sign in again.');

      const response = await fetch(
        `${api}/expenses/${expenseId}/review-flags/${encodeURIComponent(code)}/dismiss`,
        { method: 'POST', headers: { Authorization: `Bearer ${token}` } },
      );
      if (!response.ok) {
        throw new Error(`Unable to dismiss the flag (${response.status}).`);
      }

      setSummary((current) => ({
        ...current,
        review_flags: (current.review_flags ?? []).filter((flag) => flag.code !== code),
      }));
    } catch (err) {
      setDismissError(err.message || 'Unable to dismiss the flag.');
    } finally {
      setDismissingCode(null);
    }
  }

  if (!summary) {
    return (
      <div>
        <button type="button" onClick={loadSummary} disabled={loading}>
          {loading ? 'Loading summary…' : 'View approval summary'}
        </button>
        {error && <p role="alert">{error}</p>}
      </div>
    );
  }

  return (
    <section aria-label="Approval summary">
      <h4>Approval summary</h4>
      <p>
        Expense form: {summary.category} · {summary.expense_date} ·{' '}
        {summary.currency} {Number(summary.submitted_amount).toFixed(2)}
      </p>
      <p><strong>Current policy</strong> — {summary.current_policy}</p>
      {summary.warnings.map((warning) => <p key={warning}>{warning}</p>)}
      {summary.receipts.map((receipt) => {
        const comparison = receipt.amount_comparison;
        let finding = 'There is insufficient receipt evidence to compare the amounts.';
        if (comparison.amount_mismatch === true) finding = 'The form and receipt amounts differ.';
        if (comparison.amount_mismatch === false) finding = 'The form and receipt amounts match.';

        return (
          <div key={receipt.receipt_id}>
            <p>
              Receipt ({receipt.filename}): {comparison.receipt_amount ?? 'Total unavailable'}.
              {' '}{finding}
            </p>
            {receipt.warnings.map((warning) => <p key={warning}>{warning}</p>)}
          </div>
        );
      })}
      {Boolean(summary.review_flags?.length) && (
        <section aria-label="Review flags">
          <h5>Review flags</h5>
          <ul>
            {summary.review_flags.map((flag) => (
              <li key={flag.code}>
                <p><strong>{flag.explanation}</strong></p>
                <ul>
                  {flag.evidence.map((item) => <li key={item}>{item}</li>)}
                </ul>
                <p>{flag.limitation}</p>
                <button
                  type="button"
                  aria-label={`Dismiss flag: ${flag.explanation}`}
                  disabled={dismissingCode !== null}
                  onClick={() => dismissFlag(flag.code)}
                >
                  {dismissingCode === flag.code ? 'Dismissing…' : 'Dismiss flag'}
                </button>
              </li>
            ))}
          </ul>
        </section>
      )}
      {dismissError && <p role="alert">{dismissError}</p>}
      <button
        type="button"
        disabled={dismissingCode !== null}
        onClick={() => setSummary(null)}
      >
        Hide summary
      </button>
    </section>
  );
}
