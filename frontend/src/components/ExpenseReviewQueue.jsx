import { useMemo, useState } from 'react';
import { CircleCheck, CircleX, Clock, MessageSquareText, RefreshCw } from 'lucide-react';
import { authenticatedRequest } from '../services/api';
import { useApiData } from '../services/useApiData';
import { DataStatus, Pagination } from './admin/AdminControls';
import { PAGE_SIZE, formatDate, formatMoney } from './admin/adminData';
import ExpenseReviewDecisionDialog from './ExpenseReviewDecisionDialog';

const EXPENSE_DATE = new Intl.DateTimeFormat('en-US', { dateStyle: 'medium', timeZone: 'UTC' });

const REVIEW_STATUS = {
  approved: { label: 'Review approved', Icon: CircleCheck },
  denied: { label: 'Review denied', Icon: CircleX },
  pending: { label: 'Awaiting decision', Icon: Clock },
};

function ReviewRequestCard({ request, onSelectDecision }) {
  const status = request.decision || 'pending';
  const { label, Icon } = REVIEW_STATUS[status];
  const headingId = `review-request-${request.expense_id}`;

  function selectDecision(decision) {
    onSelectDecision({ expenseId: request.expense_id, decision });
  }

  return (
    <article className="review-request-card" aria-labelledby={headingId}>
      <header className="review-request-header">
        <div className="approval-card-title">
          <span className="approval-card-icon"><MessageSquareText size={20} aria-hidden="true" /></span>
          <div>
            <h3 id={headingId}>{request.category}</h3>
            <p>{request.employee_name || 'Unnamed employee'}</p>
          </div>
        </div>
        <div className="review-request-outcome">
          <strong className="approval-amount">{formatMoney(request.amount, request.currency)}</strong>
          <span className="review-request-status" data-status={status}>
            <Icon size={15} aria-hidden="true" /> {label}
          </span>
        </div>
      </header>

      <dl className="review-request-meta">
        <div>
          <dt>Expense date</dt>
          <dd><time dateTime={request.expense_date}>{EXPENSE_DATE.format(new Date(request.expense_date))}</time></dd>
        </div>
        <div>
          <dt>Review requested</dt>
          <dd><time dateTime={request.created_at}>{formatDate(request.created_at)}</time></dd>
        </div>
      </dl>

      <dl className="review-request-notes">
        {request.rejection_reason && (
          <div className="review-request-rejection">
            <dt>Rejection reason</dt>
            <dd className="review-note">{request.rejection_reason}</dd>
          </div>
        )}
        <div className="review-request-employee-note">
          <dt>Employee’s reason for review</dt>
          <dd className="review-note">{request.reason}</dd>
        </div>
      </dl>

      {(request.decided_at || request.decision_reason) && (
        <dl className="review-request-decision">
          {request.decided_at && (
            <div>
              <dt>Decision recorded</dt>
              <dd>
                <time dateTime={request.decided_at}>{formatDate(request.decided_at)}</time>
                {request.decided_by_name && ` · ${request.decided_by_name}`}
              </dd>
            </div>
          )}
          {request.decision_reason && (
            <div>
              <dt>Reviewer’s note</dt>
              <dd className="review-note">{request.decision_reason}</dd>
            </div>
          )}
        </dl>
      )}

      {request.can_decide && (
        <div className="review-actions review-request-actions">
          <button type="button" className="approval-button approval-button-reject"
            onClick={() => selectDecision('denied')}>
            Deny review
          </button>
          <button type="button" className="approval-button approval-button-confirm"
            onClick={() => selectDecision('approved')}>
            Approve expense
          </button>
        </div>
      )}
    </article>
  );
}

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
      <header className="approval-queue-heading approval-queue-toolbar">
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
          <ReviewRequestCard key={request.expense_id} request={request} onSelectDecision={setSelectedDecision} />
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
