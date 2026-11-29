import { useMemo, useState } from 'react';
import Modal from '../Modal';
import { DataStatus, Pagination } from './AdminControls';
import { PAGE_SIZE, formatMoney, useAdminData } from './adminData';

const TIMESTAMP = new Intl.DateTimeFormat('en-US', {
  dateStyle: 'medium', timeStyle: 'medium', timeZone: 'UTC',
});

const ACTION_LABELS = {
  expense_submitted: 'Expense submitted',
  expense_approved: 'Expense approved',
  expense_rejected: 'Expense rejected',
  expense_reassigned: 'Reviewer reassigned',
  expense_review_requested: 'Review requested',
  expense_review_approved: 'Review approved',
  expense_review_denied: 'Review denied',
};

export default function ExpenseAuditHistory({ expense, onClose, revision }) {
  const [offset, setOffset] = useState(0);
  const query = useMemo(() => ({ offset, limit: PAGE_SIZE }), [offset]);
  const { data, loading, error } = useAdminData(
    `/expenses/${expense.id}/audit-history`, query, revision,
  );
  const events = data?.events || [];

  return (
    <Modal title="Expense audit history" onClose={onClose}>
      <p className="muted">
        {expense.employee_name || 'Unnamed user'} · {expense.category} · {formatMoney(expense.amount, expense.currency)}
      </p>
      <DataStatus loading={loading} error={error} empty={!events.length} label="audit events" />
      {!!events.length && (
        <ol className="expense-audit-events">
          {events.map((event) => (
            <li key={event.id}>
              <strong>{ACTION_LABELS[event.action]}</strong>
              <p className="muted">{event.actor_name || event.actor_id || 'Unknown actor'}</p>
              <time dateTime={event.created_at}>{TIMESTAMP.format(new Date(event.created_at))} UTC</time>
              {event.assignment && (
                <dl className="expense-audit-assignment">
                  <dt>Previous reviewer</dt>
                  <dd>{event.assignment.previous_manager_name || event.assignment.previous_manager_id || 'Unassigned'}</dd>
                  <dt>New reviewer</dt>
                  <dd>{event.assignment.manager_name || event.assignment.manager_id || 'Unassigned'}</dd>
                </dl>
              )}
            </li>
          ))}
        </ol>
      )}
      {data && (
        <Pagination offset={offset} limit={PAGE_SIZE} total={data.total}
          onChange={setOffset} label="Audit history" />
      )}
      <div className="admin-actions">
        <button type="button" className="history-refresh" onClick={onClose}>Close</button>
      </div>
    </Modal>
  );
}
