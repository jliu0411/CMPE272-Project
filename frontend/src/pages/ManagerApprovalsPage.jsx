import { useEffect, useState } from 'react';
import { CalendarDays, Check, ChevronDown, ClipboardCheck, Clock, FileText, Inbox, MessageSquareText, RefreshCw, X } from 'lucide-react';
import { useAuth } from '../context/AuthContext';
import { API_URL } from '../services/api';
import { supabase } from '../services/supabase';
import ExpenseReviewQueue from '../components/ExpenseReviewQueue';
import ApprovalSummary from '../components/ApprovalSummary';
import { formatMoney } from '../components/admin/adminData';
import './ManagerApprovalsPage.css';

const expenseDate = new Intl.DateTimeFormat('en-US', { dateStyle: 'medium', timeZone: 'UTC' });

function ReceiptViewer({ receipt }) {
  const [open, setOpen] = useState(false);
  const [preview, setPreview] = useState(null);
  const [error, setError] = useState('');

  useEffect(() => {
    if (!open) return;

    const controller = new AbortController();
    let objectUrl;

    async function loadReceipt() {
      try {
        const { data } = await supabase.auth.getSession();
        const token = data.session?.access_token;
        if (!token) throw new Error('Please sign in again.');

        const response = await fetch(`${API_URL}/receipts/${receipt.id}/view`, {
          headers: { Authorization: `Bearer ${token}` },
          signal: controller.signal,
        });

        if (!response.ok) {
          throw new Error(`Unable to open receipt (${response.status}).`);
        }

        const file = await response.blob();
        if (controller.signal.aborted) return;

        objectUrl = URL.createObjectURL(file);
        setPreview({ url: objectUrl, type: file.type });
      } catch (err) {
        if (!controller.signal.aborted) setError(err.message);
      }
    }

    loadReceipt();

    return () => {
      controller.abort();
      if (objectUrl) URL.revokeObjectURL(objectUrl);
    };
  }, [open, receipt.id]);

  function toggleReceipt() {
    setPreview(null);
    setError('');
    setOpen(!open);
  }

  return (
    <div className="approval-receipt">
      <button className="approval-button approval-document" type="button" onClick={toggleReceipt} aria-expanded={open}>
        <FileText size={17} aria-hidden="true" />
        <span>
          {open ? 'Hide receipt' : 'View receipt'}
          <small>{receipt.original_name}</small>
        </span>
        <ChevronDown className="approval-chevron" size={16} aria-hidden="true" />
      </button>

      {open && !preview && !error && <p className="muted" role="status">Loading receipt…</p>}
      {error && <p role="alert" className="error-message">{error}</p>}

      {preview && (
        preview.type.startsWith('image/') ? (
          <img className="approval-receipt-preview" src={preview.url} alt={`Receipt: ${receipt.original_name}`} />
        ) : (
          <p>
            <a className="approval-receipt-link" href={preview.url} target="_blank" rel="noopener noreferrer">
              Open PDF receipt
            </a>
          </p>
        )
      )}
    </div>
  );
}

function DecisionControls({ expenseId, onSaved }) {
  const [reason, setReason] = useState('');
  const [saving, setSaving] = useState(false);
  const [error, setError] = useState('');

  async function submitDecision(decision) {
    const note = reason.trim();
    if (decision === 'rejected' && !note) {
      setError('Enter a reason before rejecting this expense.');
      return;
    }

    setSaving(true);
    setError('');

    try {
      const { data } = await supabase.auth.getSession();
      const token = data.session?.access_token;
      if (!token) throw new Error('Please sign in again.');

      const params = new URLSearchParams({ expense_id: expenseId, decision });
      if (note) params.set('reason', note);

      const response = await fetch(`${API_URL}/approve?${params}`, {
        method: 'POST',
        headers: { Authorization: `Bearer ${token}` },
      });
      const result = await response.json().catch(() => ({}));

      if (!response.ok) {
        throw new Error(
          typeof result.detail === 'string'
            ? result.detail
            : `Unable to save decision (${response.status}).`
        );
      }

      onSaved(result.expense_id, result.status);
    } catch (err) {
      setError(err.message || 'Unable to save decision.');
    } finally {
      setSaving(false);
    }
  }

  return (
    <div className="approval-decision" aria-busy={saving}>
      <label htmlFor={`approval-note-${expenseId}`}>
        Decision note
        <span>Required to reject</span>
      </label>
      <textarea
        id={`approval-note-${expenseId}`}
        value={reason}
        onChange={(event) => setReason(event.target.value)}
        placeholder="Add a note"
        disabled={saving}
        rows={2}
      />
      {error && <p className="error-message" role="alert">{error}</p>}
      <div className="approval-decision-actions">
        <button className="approval-button approval-button-reject" type="button" disabled={saving}
          onClick={() => submitDecision('rejected')}>
          <X size={16} aria-hidden="true" /> Reject
        </button>
        <button className="approval-button approval-button-confirm" type="button" disabled={saving}
          onClick={() => submitDecision('approved')}>
          <Check size={16} aria-hidden="true" /> Approve
        </button>
      </div>
    </div>
  );
}

function PendingApprovals() {
  const { user } = useAuth();
  const reviewerId = user?.id;
  const [requests, setRequests] = useState([]);
  const [decisionMessage, setDecisionMessage] = useState('');
  const [loading, setLoading] = useState(true);
  const [error, setError] = useState('');
  const [revision, setRevision] = useState(0);

  function handleDecisionSaved(expenseId, status) {
    setRequests((current) => current.filter((item) => item.id !== expenseId));
    setDecisionMessage(`Expense ${status}.`);
  }
  useEffect(() => {
    if (!reviewerId) return;
    let active = true;

    async function loadRequests() {
      setLoading(true);
      setError('');
      setRequests([]);

      try {
        const { data, error } = await supabase
          .from('expenses')
          .select('id, category, description, amount, currency, expense_date, receipts(id, original_name)')
          .neq('employee_id', reviewerId)
          .eq('status', 'pending')
          .order('created_at', { ascending: false });

        if (error) throw error;
        if (active) setRequests(data ?? []);
      } catch (err) {
        if (active) setError(err.message || 'Unable to load pending requests.');
      } finally {
        if (active) setLoading(false);
      }
    }

    loadRequests();
    return () => { active = false; };
  }, [reviewerId, revision]);

  return (
    <section aria-labelledby="pending-expenses-title">
      <header className="approval-queue-heading approval-queue-toolbar">
        <div className="approval-queue-heading-label">
          <h2 id="pending-expenses-title">Pending expense requests</h2>
          {!loading && !error && (
            <span className="approval-count">{requests.length} pending</span>
          )}
        </div>
        <button type="button" className="approval-button" disabled={loading}
          onClick={() => setRevision((current) => current + 1)}>
          <RefreshCw size={15} aria-hidden="true" /> Refresh
        </button>
      </header>
      {decisionMessage && <p className="success-message" role="status">{decisionMessage}</p>}

      {loading && <p className="approval-empty" role="status">Loading pending requests…</p>}
      {error && <p className="error-message" role="alert">{error}</p>}
      {!loading && !error && requests.length === 0 && (
        <div className="approval-empty">
          <Inbox size={24} aria-hidden="true" />
          <p>No pending expense requests.</p>
        </div>
      )}

      <div className="approval-card-list">
        {requests.map((request) => (
          <article className="approval-card" key={request.id} aria-labelledby={`approval-${request.id}`}>
            <div className="approval-card-details">
              <header className="approval-card-heading">
                <div className="approval-card-title">
                  <span className="approval-card-icon"><FileText size={21} aria-hidden="true" /></span>
                  <div>
                    <h3 id={`approval-${request.id}`}>{request.category}</h3>
                    <time dateTime={request.expense_date}>
                      <CalendarDays size={14} aria-hidden="true" />
                      {expenseDate.format(new Date(request.expense_date))}
                    </time>
                  </div>
                </div>
                <strong className="approval-amount">{formatMoney(request.amount, request.currency)}</strong>
              </header>
              <p className="approval-description">{request.description}</p>
              <div className="approval-evidence">
                {request.receipts?.length ? request.receipts.map((receipt) => (
                  <ReceiptViewer key={receipt.id} receipt={receipt} />
                )) : <p className="approval-no-receipt"><FileText size={16} aria-hidden="true" /> No receipt attached</p>}
                <ApprovalSummary expenseId={request.id} />
              </div>
            </div>
            <DecisionControls expenseId={request.id} onSaved={handleDecisionSaved} />
          </article>
        ))}
      </div>
    </section>
  );
}

export default function ManagerApprovalsPage() {
  const [tab, setTab] = useState('pending');

  return (
    <div className="manager-approvals">
      <header className="approval-page-heading">
        <span className="approval-page-icon"><ClipboardCheck size={25} aria-hidden="true" /></span>
        <div>
          <h1>Expense Approvals</h1>
          <p>Review pending expenses and requests to reconsider a decision.</p>
        </div>
      </header>
      <nav className="manager-approval-tabs" aria-label="Expense approvals">
        <button type="button"
          aria-pressed={tab === 'pending'} onClick={() => setTab('pending')}>
          <Clock size={16} aria-hidden="true" /> Pending approvals
        </button>
        <button type="button"
          aria-pressed={tab === 'reviews'} onClick={() => setTab('reviews')}>
          <MessageSquareText size={16} aria-hidden="true" /> Review requests
        </button>
      </nav>
      {tab === 'pending' ? <PendingApprovals /> : <ExpenseReviewQueue />}
    </div>
  );
}
