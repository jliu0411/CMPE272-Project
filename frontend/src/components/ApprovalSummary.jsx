import { useState } from 'react';
import { supabase } from '../services/supabase';

export default function ApprovalSummary({ expenseId }) {
  const [summary, setSummary] = useState(null);
  const [loading, setLoading] = useState(false);
  const [error, setError] = useState('');

  async function loadSummary() {
    setLoading(true);
    setError('');
    try {
      const { data } = await supabase.auth.getSession();
      const token = data.session?.access_token;
      if (!token) throw new Error('Please sign in again.');

      const api = import.meta.env.VITE_API_URL || 'http://localhost:8000';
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
      <button type="button" onClick={() => setSummary(null)}>Hide summary</button>
    </section>
  );
}
