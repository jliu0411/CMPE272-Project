import { useState } from 'react';
import { authenticatedRequest } from '../services/api';
import Modal from './Modal';

export default function ExpenseReviewDialog({ expense, onClose, onSaved }) {
  const [reason, setReason] = useState('');
  const [saving, setSaving] = useState(false);
  const [error, setError] = useState('');
  const existing = expense.review_request;
  const title = existing?.decision ? 'Review decision' : existing ? 'Review request submitted' : 'Request a review';

  async function submit(event) {
    event.preventDefault();
    if (saving) return;
    const note = reason.trim();
    if (!note) {
      setError('Enter a reason for requesting a review.');
      return;
    }

    setSaving(true);
    setError('');
    try {
      const request = await authenticatedRequest(`/expenses/${expense.id}/review-request`, {
        method: 'POST', body: { reason: note },
      });
      onSaved(request);
      onClose();
    } catch (err) {
      setError(err.message);
    } finally {
      setSaving(false);
    }
  }

  return (
    <Modal title={title} onClose={onClose} preventClose={saving}>
      {expense.rejection_reason && (
        <>
          <h3>Rejection reason</h3>
          <p className="review-note">{expense.rejection_reason}</p>
        </>
      )}
      {existing ? (
        <>
          <h3>Your reason for review</h3>
          <p className="review-note">{existing.reason}</p>
          {existing.decision && (
            <>
              <h3>Outcome</h3>
              <p>{existing.decision === 'approved' ? 'The expense was approved.' : 'The review was denied.'}</p>
              {existing.decision_reason && <p className="review-note">{existing.decision_reason}</p>}
            </>
          )}
          <div className="review-actions">
            <button className="history-refresh" type="button" onClick={onClose}>Close</button>
          </div>
        </>
      ) : (
        <form onSubmit={submit}>
          <p className="muted">Explain why this expense should be reconsidered.</p>
          <div className="form-group">
            <label htmlFor="expense-review-reason">Reason for review</label>
            <textarea id="expense-review-reason" value={reason} maxLength={1000} disabled={saving}
              onChange={(event) => setReason(event.target.value)} rows={4} />
          </div>
          {error && <p role="alert" className="error-message">{error}</p>}
          <div className="review-actions">
            <button className="history-refresh" type="button" disabled={saving} onClick={onClose}>Cancel</button>
            <button className="primary-button" type="submit" disabled={saving}>
              {saving ? 'Submitting…' : 'Submit review request'}
            </button>
          </div>
        </form>
      )}
    </Modal>
  );
}
