import { useState } from 'react';
import { authenticatedRequest } from '../services/api';
import Modal from './Modal';

export default function ExpenseReviewDecisionDialog({ expenseId, decision, onClose, onSaved }) {
  const [reason, setReason] = useState('');
  const [saving, setSaving] = useState(false);
  const [error, setError] = useState('');
  const denying = decision === 'denied';
  const action = denying ? 'Deny review' : 'Approve expense';

  async function submit(event) {
    event.preventDefault();
    if (saving) return;
    const note = reason.trim();
    if (denying && !note) {
      setError('Enter a reason for denying the review.');
      return;
    }

    setSaving(true);
    setError('');
    try {
      const result = await authenticatedRequest(`/review-requests/${expenseId}`, {
        method: 'PATCH', body: { decision, reason: note || null },
      });
      onSaved(result);
      onClose();
    } catch (err) {
      setError(err.message);
    } finally {
      setSaving(false);
    }
  }

  return (
    <Modal title={action} onClose={onClose} preventClose={saving}>
      <p className="muted">
        {denying
          ? 'Denying the review upholds the original rejection. The employee can read your reason.'
          : 'Approving the review changes the expense status to Approved.'}
      </p>
      <form onSubmit={submit}>
        <div className="form-group">
          <label htmlFor="expense-review-decision-note">
            {denying ? 'Denial reason' : 'Approval note (optional)'}
          </label>
          <textarea id="expense-review-decision-note" value={reason} maxLength={1000} rows={4}
            disabled={saving} onChange={(event) => setReason(event.target.value)} />
        </div>
        {error && <p role="alert" className="error-message">{error}</p>}
        <div className="review-actions">
          <button className="history-refresh" type="button" disabled={saving} onClick={onClose}>Cancel</button>
          <button className="primary-button" type="submit" disabled={saving}>
            {saving ? 'Saving…' : action}
          </button>
        </div>
      </form>
    </Modal>
  );
}
