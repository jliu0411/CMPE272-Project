import { useState } from 'react';
import Modal from '../Modal';

export function AdminDialog({ title, submitLabel, onClose, onSubmit, children }) {
  const [saving, setSaving] = useState(false);
  const [error, setError] = useState('');

  async function handleSubmit(event) {
    event.preventDefault();
    if (saving) return;
    setSaving(true);
    setError('');
    try {
      await onSubmit();
      onClose();
    } catch (err) {
      setError(err.message);
    } finally {
      setSaving(false);
    }
  }

  return (
    <Modal title={title} onClose={onClose} preventClose={saving}>
      <form onSubmit={handleSubmit} noValidate>
        <fieldset disabled={saving}>{children}</fieldset>
        {error && <p className="error-message" role="alert">{error}</p>}
        <div className="admin-actions">
          <button type="button" className="history-refresh" onClick={onClose} disabled={saving}>
            Cancel
          </button>
          <button type="submit" className="primary-button" disabled={saving}>
            {saving ? 'Saving…' : submitLabel}
          </button>
        </div>
      </form>
    </Modal>
  );
}

export function DataStatus({ loading, error, empty, label }) {
  if (loading) return <p role="status">Loading {label}…</p>;
  if (error) return <p className="error-message" role="alert">{error}</p>;
  if (empty) return <p className="muted">No {label} found.</p>;
  return null;
}

export function Pagination({ offset, limit, total, onChange, label }) {
  if (offset === 0 && total <= limit) return null;

  return (
    <nav className="history-pagination" aria-label={`${label} pagination`}>
      <span>
        {total > offset
          ? <>{offset + 1}–{Math.min(offset + limit, total)} of {total}</>
          : <>Page {Math.floor(offset / limit) + 1}</>}
      </span>
      <button type="button" className="history-refresh" disabled={offset === 0}
        onClick={() => onChange(offset - limit)}>
        Previous
      </button>
      <button type="button" className="history-refresh" disabled={offset + limit >= total}
        onClick={() => onChange(offset + limit)}>
        Next
      </button>
    </nav>
  );
}
