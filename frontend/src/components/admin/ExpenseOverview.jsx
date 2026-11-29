import { useMemo, useState } from 'react';
import { EXPENSE_CATEGORIES } from '../../services/expenseCategories';
import { DataStatus, Pagination } from './AdminControls';
import { PAGE_SIZE, formatDate, formatMoney, useAdminData } from './adminData';
import ExpenseAuditHistory from './ExpenseAuditHistory';

const DATE_ONLY_FORMAT = new Intl.DateTimeFormat('en-US', { dateStyle: 'medium', timeZone: 'UTC' });
const STATUSES = ['Pending', 'Approved', 'Rejected'];

export default function ExpenseOverview({ revision }) {
  const [filters, setFilters] = useState({ search: '', status: '', category: '', sort: 'date_desc' });
  const [offset, setOffset] = useState(0);
  const [auditExpense, setAuditExpense] = useState(null);
  const query = useMemo(() => ({ ...filters, offset, limit: PAGE_SIZE }), [filters, offset]);
  const { data, loading, error } = useAdminData('/expenses', query, revision);
  const expenses = data?.expenses || [];
  const categories = new Map(EXPENSE_CATEGORIES.map((category) => [category.toLowerCase(), category]));
  for (const category of [...(data?.categories || []), filters.category].filter(Boolean)) {
    if (!categories.has(category.toLowerCase())) categories.set(category.toLowerCase(), category);
  }

  function change(event) {
    setFilters({ ...filters, [event.target.name]: event.target.value });
    setOffset(0);
  }

  return (
    <section className="admin-panel" aria-labelledby="admin-expenses-title">
      <h2 id="admin-expenses-title">Company expenses</h2>
      <div className="admin-fields">
        <label className="admin-field">
          Search by employee name
          <input type="search" name="search" maxLength={200} value={filters.search} onChange={change} />
        </label>
        <label className="admin-field">
          Filter by status
          <select name="status" value={filters.status} onChange={change}>
            <option value="">All statuses</option>
            {STATUSES.map((status) => <option key={status} value={status.toLowerCase()}>{status}</option>)}
          </select>
        </label>
        <label className="admin-field">
          Filter by category
          <select name="category" value={filters.category} onChange={change}>
            <option value="">All categories</option>
            {[...categories.values()].map((category) => <option key={category}>{category}</option>)}
          </select>
        </label>
        <label className="admin-field">
          Sort by
          <select name="sort" value={filters.sort} onChange={change}>
            <option value="date_desc">Expense date, newest first</option>
            <option value="date_asc">Expense date, oldest first</option>
            <option value="amount_desc">Amount, highest first</option>
            <option value="amount_asc">Amount, lowest first</option>
          </select>
        </label>
      </div>
      <DataStatus loading={loading} error={error} empty={!expenses.length} label="matching expenses" />
      {!!expenses.length && (
        <div className="history-table-scroll" tabIndex={0} role="region" aria-label="Company expenses table">
          <table className="history-table">
            <thead>
              <tr>
                <th scope="col">Employee</th>
                <th scope="col">Category</th>
                <th scope="col">Amount</th>
                <th scope="col">Expense date</th>
                <th scope="col">Status</th>
                <th scope="col">Assigned manager</th>
                <th scope="col">Submitted</th>
                <th scope="col">Audit history</th>
              </tr>
            </thead>
            <tbody>
              {expenses.map((expense) => (
                <tr key={expense.id}>
                  <td><strong>{expense.employee_name || 'Unnamed user'}</strong></td>
                  <td>{expense.category}</td>
                  <td className="history-amount">{formatMoney(expense.amount, expense.currency)}</td>
                  <td>{DATE_ONLY_FORMAT.format(new Date(expense.expense_date))}</td>
                  <td><span className={`history-status status-${expense.status}`}>{expense.status}</span></td>
                  <td>{expense.manager_name || (expense.assigned_manager_id ? 'Unnamed reviewer' : 'Unassigned')}</td>
                  <td>{formatDate(expense.created_at)}</td>
                  <td>
                    <button type="button" className="history-refresh"
                      aria-label={`View audit history for ${expense.employee_name || 'unnamed user'}, ${expense.category}`}
                      onClick={() => setAuditExpense(expense)}>
                      History
                    </button>
                  </td>
                </tr>
              ))}
            </tbody>
          </table>
        </div>
      )}
      {!loading && !error && <Pagination offset={offset} limit={PAGE_SIZE} total={data.total}
        onChange={setOffset} label="Expenses" />}
      {auditExpense && (
        <ExpenseAuditHistory expense={auditExpense} revision={revision} onClose={() => setAuditExpense(null)} />
      )}
    </section>
  );
}
