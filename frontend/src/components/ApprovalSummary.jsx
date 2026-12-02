import { useState } from 'react';
import { ChevronDown, ClipboardList } from 'lucide-react';
import { API_URL } from '../services/api';
import { supabase } from '../services/supabase';

const FLAG_LABELS = {
  policy_conflict: 'Policy rule violation',
  unusual_amount: 'Historical spending observation',
  possible_duplicate: 'Possible duplicate expense',
  possible_receipt_match: 'Possible match from extracted receipt details',
};

export default function ApprovalSummary({ expenseId }) {
  const [summary, setSummary] = useState(null);
  const [loading, setLoading] = useState(false);
  const [error, setError] = useState('');
  const [dismissingCode, setDismissingCode] = useState(null);
  const [dismissError, setDismissError] = useState('');

  async function loadSummary() {
    setLoading(true);
    setError('');
    setDismissError('');
    try {
      const { data } = await supabase.auth.getSession();
      const token = data.session?.access_token;
      if (!token) throw new Error('Please sign in again.');

      const response = await fetch(`${API_URL}/expenses/${expenseId}/approval-summary`, {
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
        `${API_URL}/expenses/${expenseId}/review-flags/${encodeURIComponent(code)}/dismiss`,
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
      <div className="approval-summary">
        <button className="approval-button approval-document" type="button" onClick={loadSummary} disabled={loading} aria-expanded="false">
          <ClipboardList size={17} aria-hidden="true" />
          {loading ? 'Loading summary…' : 'View approval summary'}
          <ChevronDown className="approval-chevron" size={16} aria-hidden="true" />
        </button>
        {error && <p className="error-message" role="alert">{error}</p>}
      </div>
    );
  }

  return (
    <section className="approval-summary approval-summary-open" aria-label="Approval summary">
      <button
        className="approval-button approval-document"
        type="button"
        aria-expanded="true"
        disabled={dismissingCode !== null}
        onClick={() => setSummary(null)}
      >
        <ClipboardList size={17} aria-hidden="true" />
        Hide summary
        <ChevronDown className="approval-chevron" size={16} aria-hidden="true" />
      </button>
      <p>
        Expense form: {summary.category} · {summary.expense_date} ·{' '}
        {summary.currency} {Number(summary.submitted_amount).toFixed(2)}
      </p>
      <p><strong>Current policy</strong> — {summary.current_policy}</p>
      {summary.warnings.map((warning) => <p key={warning}>{warning}</p>)}
      {summary.receipts.map((receipt) => {
        const { amount_mismatch: mismatch, receipt_amount: total } = receipt.amount_comparison;
        const status = mismatch === false ? 'match' : mismatch === true ? 'mismatch' : 'unknown';
        const finding = {
          match: 'Total matches',
          mismatch: 'Total or currency differs',
          unknown: total ? 'Currency unclear' : 'Total unavailable',
        }[status];

        return (
          <div key={receipt.receipt_id} className="approval-receipt-check">
            <div className="approval-receipt-check-heading">
              <div>
                <strong>{receipt.filename}</strong>
                {total && <p>Receipt total {total}</p>}
              </div>
              <span className="approval-receipt-check-status" data-status={status}>{finding}</span>
            </div>
            {receipt.warnings.map((warning) => <p key={warning}>{warning}</p>)}
          </div>
        );
      })}
      {Boolean(summary.review_flags?.length) && (
        <section className="approval-flags" aria-labelledby={`approval-flags-${expenseId}`}>
          <h4 id={`approval-flags-${expenseId}`}>Review flags</h4>
          <ul>
            {summary.review_flags.map((flag) => (
              <li key={flag.code}>
                <p><strong>{FLAG_LABELS[flag.code] ?? 'Review observation'}</strong></p>
                <p><strong>{flag.explanation}</strong></p>
                <ul>
                  {flag.evidence.map((item) => <li key={item}>{item}</li>)}
                </ul>
                <p>{flag.limitation}</p>
                <button
                  className="approval-button"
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
      {dismissError && <p className="error-message" role="alert">{dismissError}</p>}
    </section>
  );
}
