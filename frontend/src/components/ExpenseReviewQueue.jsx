import { useMemo, useState } from 'react';
import { RefreshCw } from 'lucide-react';
import { authenticatedRequest } from '../services/api';
import { useApiData } from '../services/useApiData';
import { DataStatus, Pagination } from './admin/AdminControls';
import { PAGE_SIZE, formatDate, formatMoney } from './admin/adminData';
import ExpenseReviewDecisionDialog from './ExpenseReviewDecisionDialog';

const EXPENSE_DATE = new Intl.DateTimeFormat('en-US', { dateStyle: 'medium', timeZone: 'UTC' });

export default function ExpenseReviewQueue() {
  const [offset, setOffset] = useState(0);
  const [revision, setRevision] = useState(0);
  const [selectedDecision, setSelectedDecision] = useState(null);
  const [notice, setNotice] = useState('');
  const query = useMemo(() => ({ offset, limit: PAGE_SIZE }), [offset]);
  const { data, error, loading } = useApiData(authenticatedRequest, '/review-requests', query, revision);
  const requests = data?.review_requests || [];

  function saveDecision(result) {
    setNotice(result.decision === 'approved' ? 'Expense approved.' : 'Review denied.');
    setRevision((current) => current + 1);
  }

  return (
    <section className="approval-review-queue" aria-labelledby="expense-review-queue-title">
      <header className="approval-queue-heading">
        <h2 id="expense-review-queue-title">Review requests for rejected expenses</h2>
        <button type="button" className="approval-button" disabled={loading}
          onClick={() => setRevision((current) => current + 1)}>
          <RefreshCw size={15} aria-hidden="true" /> Refresh
        </button>
      </header>
      <div className="expense-review-queue">
        {notice && <p className="success-message" role="status">{notice}</p>}
        <DataStatus loading={loading} error={error} empty={!requests.length} label="review requests" />
        {requests.map((request) => (
          <article key={request.expense_id}>
            <header className="approval-card-heading">
              <div>
                <h3>{request.category}</h3>
                <p className="muted">
                  {request.employee_name || 'Unnamed employee'} · {EXPENSE_DATE.format(new Date(request.expense_date))}
                </p>
              </div>
              <strong className="approval-amount">{formatMoney(request.amount, request.currency)}</strong>
            </header>
            <dl>
              <dt>Review requested</dt>
              <dd>{formatDate(request.created_at)}</dd>
              <dt>Assigned reviewer</dt>
              <dd>{request.manager_name || (request.assigned_manager_id ? 'Unnamed reviewer' : 'Unassigned')}</dd>
              {request.rejection_reason && (
                <>
                  <dt>Rejection reason</dt>
                  <dd className="review-note">{request.rejection_reason}</dd>
                </>
              )}
              <dt>Employee’s reason for review</dt>
              <dd className="review-note">{request.reason}</dd>
              <dt>Review status</dt>
              <dd>
                {request.decision === 'approved' ? 'Review approved'
                  : request.decision === 'denied' ? 'Review denied' : 'Awaiting decision'}
              </dd>
              {request.decided_at && (
                <>
                  <dt>Decision recorded</dt>
                  <dd>{formatDate(request.decided_at)}{request.decided_by_name && ` · ${request.decided_by_name}`}</dd>
                </>
              )}
              {request.decision_reason && (
                <>
                  <dt>Reviewer’s note</dt>
                  <dd className="review-note">{request.decision_reason}</dd>
                </>
              )}
            </dl>
            {request.can_decide && (
              <div className="review-actions">
                <button type="button" className="approval-button approval-button-reject"
                  onClick={() => setSelectedDecision({ expenseId: request.expense_id, decision: 'denied' })}>
                  Deny review
                </button>
                <button type="button" className="approval-button approval-button-confirm"
                  onClick={() => setSelectedDecision({ expenseId: request.expense_id, decision: 'approved' })}>
                  Approve expense
                </button>
              </div>
            )}
          </article>
        ))}
        {data && <Pagination offset={offset} limit={PAGE_SIZE} total={data.total}
          onChange={setOffset} label="Review requests" />}
      </div>
      {selectedDecision && (
        <ExpenseReviewDecisionDialog {...selectedDecision} onSaved={saveDecision}
          onClose={() => setSelectedDecision(null)} />
      )}
    </section>
  );
}
