import { useState } from 'react';
import { DataStatus } from './AdminControls';
import { formatMoney, useAdminData } from './adminData';

const ALL_DATES = { start_date: '', end_date: '' };
const MONTH_FORMAT = new Intl.DateTimeFormat('en-US', {
  month: 'short', year: 'numeric', timeZone: 'UTC',
});
const AMOUNT_COLUMNS = [
  ['approved_amount', 'Approved', 'approved_count'],
  ['pending_amount', 'Pending', 'pending_count'],
  ['rejected_amount', 'Rejected', 'rejected_count'],
  ['total_amount', 'Total requested'],
];

function ReportTable({ id, title, group, label, rows }) {
  return (
    <section aria-labelledby={id}>
      <h3 id={id}>{title}</h3>
      <div className="history-table-scroll" tabIndex={0} role="region" aria-labelledby={id}>
        <table className="history-table" aria-labelledby={id}>
          <thead>
            <tr>
              {group && <th scope="col">{label}</th>}
              <th scope="col">Currency</th>
              <th scope="col" className="report-number">Requests</th>
              {AMOUNT_COLUMNS.map(([field, heading]) => (
                <th key={field} scope="col" className="report-number">{heading}</th>
              ))}
            </tr>
          </thead>
          <tbody>
            {rows.map((row) => (
              <tr key={`${group ? row[group] : ''}:${row.currency}`}>
                {group && (
                  <th scope="row">
                    {group === 'month' ? MONTH_FORMAT.format(new Date(row.month)) : row[group]}
                  </th>
                )}
                {group ? <td>{row.currency}</td> : <th scope="row">{row.currency}</th>}
                <td className="report-number">{row.expense_count.toLocaleString('en-US')}</td>
                {AMOUNT_COLUMNS.map(([field, , countField]) => {
                  const count = row[countField];
                  return (
                    <td key={field} className="report-number">
                      {formatMoney(row[field], row.currency)}
                      {!group && count != null && (
                        <small className="report-count">{count.toLocaleString('en-US')} {count === 1 ? 'request' : 'requests'}</small>
                      )}
                    </td>
                  );
                })}
              </tr>
            ))}
          </tbody>
        </table>
      </div>
    </section>
  );
}

export default function SpendingReport({ revision }) {
  const [draft, setDraft] = useState(ALL_DATES);
  const [period, setPeriod] = useState(ALL_DATES);
  const [validationError, setValidationError] = useState('');
  const { data, loading, error } = useAdminData('/spending-report', period, revision);

  function changeDate(event) {
    const { name, value } = event.target;
    setDraft({ ...draft, [name]: value });
    setValidationError('');
  }

  function applyDates(event) {
    event.preventDefault();
    if (draft.start_date && draft.end_date && draft.start_date > draft.end_date) {
      setValidationError('Start date must be on or before end date.');
      return;
    }
    setPeriod(draft);
  }

  function clearDates() {
    setDraft(ALL_DATES);
    setPeriod(ALL_DATES);
    setValidationError('');
  }

  return (
    <section className="admin-panel" aria-labelledby="admin-spending-report-title">
      <h2 id="admin-spending-report-title">Spending report</h2>
      <p className="muted">Filter by expense date. Amounts are shown in their original currency.</p>
      <form className="admin-fields" onSubmit={applyDates}>
        <label className="admin-field">
          Start date
          <input type="date" name="start_date" value={draft.start_date} onChange={changeDate} />
        </label>
        <label className="admin-field">
          End date
          <input type="date" name="end_date" value={draft.end_date} onChange={changeDate} />
        </label>
        <div className="admin-actions">
          <button type="submit" className="primary-button">Apply dates</button>
          <button type="button" className="history-refresh" onClick={clearDates}>Clear dates</button>
        </div>
      </form>
      {validationError && <p role="alert" className="error-message">{validationError}</p>}
      <DataStatus loading={loading} error={error} label="spending report" />
      {data?.totals.length === 0 && <p className="muted">No expenses found for this period.</p>}
      {!!data?.totals.length && (
        <div className="report-tables">
          <ReportTable id="spending-by-status" title="By status" rows={data.totals} />
          <ReportTable id="spending-by-category" title="By category" group="category" label="Category"
            rows={data.by_category} />
          <ReportTable id="spending-by-month" title="By month" group="month" label="Expense month"
            rows={data.by_month} />
        </div>
      )}
    </section>
  );
}
