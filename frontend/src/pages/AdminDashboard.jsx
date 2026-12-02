import { useState } from 'react';
import { RefreshCw } from 'lucide-react';
import { useAuth } from '../context/AuthContext';
import UserManagement from '../components/admin/UserManagement';
import PolicyManagement from '../components/admin/PolicyManagement';
import ExpenseOverview from '../components/admin/ExpenseOverview';
import SpendingReport from '../components/admin/SpendingReport';
import CategoryFeedbackMetrics from '../components/admin/CategoryFeedbackMetrics';
import './AdminDashboard.css';

const SECTIONS = { users: 'Users', policies: 'Policies', expenses: 'Expenses', reports: 'Reports', feedback: 'AI feedback' };

export default function AdminDashboard() {
  const { user } = useAuth();
  const [section, setSection] = useState('users');
  const [revision, setRevision] = useState(0);
  const [notice, setNotice] = useState('');

  function refresh() {
    setRevision((current) => current + 1);
  }

  function onSaved(message) {
    setNotice(message);
    refresh();
  }

  return (
    <div className="admin-dashboard">
      <header className="history-header">
        <div>
          <h1>Administration</h1>
          <p>Manage accounts, reimbursement policies, and company expenses.</p>
        </div>
        <button type="button" className="history-refresh" onClick={refresh}>
          <RefreshCw size={16} aria-hidden="true" />
          Refresh
        </button>
      </header>
      <nav aria-label="Administration sections" className="admin-sections">
        {Object.entries(SECTIONS).map(([value, label]) => (
          <button type="button" className="history-filter" aria-pressed={section === value} key={value}
            onClick={() => { setSection(value); setNotice(''); }}>
            {label}
          </button>
        ))}
      </nav>
      {notice && <p role="status" className="success-message">{notice}</p>}
      {section === 'users' && <UserManagement actorId={user.id} revision={revision} onSaved={onSaved} />}
      {section === 'policies' && <PolicyManagement revision={revision} onSaved={onSaved} />}
      {section === 'expenses' && <ExpenseOverview revision={revision} />}
      {section === 'reports' && <SpendingReport revision={revision} />}
      {section === 'feedback' && <CategoryFeedbackMetrics revision={revision} />}
    </div>
  );
}
