import { useMemo, useState } from 'react';
import { adminRequest } from '../../services/api';
import { AdminDialog, DataStatus, Pagination } from './AdminControls';
import { PAGE_SIZE, ROLE_LABELS, formatDate, useAdminData, userName } from './adminData';

const USER_COUNTS = [
  ['total_users', 'Registered users'],
  ['total_employees', 'Employees'],
  ['total_managers', 'Managers'],
];

function UserCounts({ revision }) {
  const { data, loading, error } = useAdminData('/dashboard', undefined, revision);
  if (!data) return <DataStatus loading={loading} error={error} label="user totals" />;

  return (
    <dl className="admin-user-counts" aria-label="User totals">
      {USER_COUNTS.map(([field, label]) => (
        <div key={field}>
          <dt>{label}</dt>
          <dd>{data[field].toLocaleString('en-US')}</dd>
        </div>
      ))}
    </dl>
  );
}

function RoleDialog({ user, onClose, onSaved }) {
  const [role, setRole] = useState(user.role);

  async function save() {
    if (role === user.role) throw new Error('Choose a different role.');
    await adminRequest(`/users/${user.id}/role`, { method: 'PATCH', body: { role } });
    onSaved(`${userName(user)} now has the ${ROLE_LABELS[role]} role.`);
  }

  return (
    <AdminDialog title={`Change role for ${userName(user)}`} submitLabel="Confirm role change"
      onClose={onClose} onSubmit={save}>
      <label className="admin-field">
        Application role
        <select value={role} onChange={(event) => setRole(event.target.value)}>
          {Object.entries(ROLE_LABELS).map(([value, label]) => (
            <option key={value} value={value}>{label}</option>
          ))}
        </select>
      </label>
      {role === 'admin' && <p className="muted">Administrators can manage users and policies and view company-wide expenses.</p>}
    </AdminDialog>
  );
}

function ManagerDialog({ user, onClose, onSaved }) {
  const [manager, setManager] = useState({ id: user.manager_id || '', name: user.manager_name || 'Current reviewer' });
  const [search, setSearch] = useState('');
  const [offset, setOffset] = useState(0);
  const query = useMemo(() => ({
    reviewers_only: true, exclude_id: user.id, search, offset, limit: PAGE_SIZE,
  }), [user.id, search, offset]);
  const { data, loading, error } = useAdminData('/users', query);
  const reviewers = data?.users || [];

  async function save() {
    const result = await adminRequest(`/users/${user.id}/manager`, {
      method: 'PATCH', body: { manager_id: manager.id || null },
    });
    const message = manager.id ? 'Manager assignment saved.' : 'Manager assignment removed.';
    const moved = result.pending_moved;
    onSaved(moved ? `${message} ${moved} pending ${moved === 1 ? 'request' : 'requests'} transferred.` : message);
  }

  return (
    <AdminDialog title={`Assign manager for ${userName(user)}`} submitLabel="Confirm assignment"
      onClose={onClose} onSubmit={save}>
      <p className="muted">Pending requests move to the new reviewer. Resolve pending requests before removing an assignment.</p>
      <div className="admin-fields">
        <label className="admin-field">
          Search reviewers
          <input type="search" maxLength={200} value={search} onChange={(event) => {
            setSearch(event.target.value);
            setOffset(0);
          }} />
        </label>
        <label className="admin-field">
          Assigned manager
          <select value={manager.id} onChange={(event) => {
            const reviewer = reviewers.find((item) => item.id === event.target.value);
            setManager(reviewer ? { id: reviewer.id, name: userName(reviewer) } : { id: '', name: '' });
          }}>
            <option value="">No manager</option>
            {manager.id && !reviewers.some((item) => item.id === manager.id) && (
              <option value={manager.id}>{manager.name}</option>
            )}
            {reviewers.map((reviewer) => (
              <option key={reviewer.id} value={reviewer.id}>
                {userName(reviewer)} ({ROLE_LABELS[reviewer.role]}{reviewer.email && reviewer.full_name?.trim() ? ` · ${reviewer.email}` : ''})
              </option>
            ))}
          </select>
        </label>
      </div>
      <DataStatus loading={loading} error={error} empty={!reviewers.length} label="eligible reviewers" />
      {!loading && !error && <Pagination offset={offset} limit={PAGE_SIZE} total={data.total}
        onChange={setOffset} label="Reviewers" />}
    </AdminDialog>
  );
}

export default function UserManagement({ actorId, revision, onSaved }) {
  const [search, setSearch] = useState('');
  const [role, setRole] = useState('');
  const [offset, setOffset] = useState(0);
  const [edit, setEdit] = useState(null);
  const query = useMemo(() => ({ search, role, offset, limit: PAGE_SIZE }), [search, role, offset]);
  const { data, loading, error } = useAdminData('/users', query, revision);
  const users = data?.users || [];

  return (
    <section className="admin-panel" aria-labelledby="admin-users-title">
      <h2 id="admin-users-title">User management</h2>
      <UserCounts revision={revision} />
      <div className="admin-fields">
        <label className="admin-field">
          Search by name or email
          <input type="search" value={search} maxLength={200} onChange={(event) => {
            setSearch(event.target.value);
            setOffset(0);
          }} />
        </label>
        <label className="admin-field">
          Filter by role
          <select value={role} onChange={(event) => {
            setRole(event.target.value);
            setOffset(0);
          }}>
            <option value="">All roles</option>
            {Object.entries(ROLE_LABELS).map(([value, label]) => (
              <option key={value} value={value}>{label}</option>
            ))}
          </select>
        </label>
      </div>
      <DataStatus loading={loading} error={error} empty={!users.length} label="users" />
      {!!users.length && (
        <div className="history-table-scroll" tabIndex={0} role="region" aria-label="Registered users">
          <table className="history-table">
            <thead>
              <tr>
                <th scope="col">Full name</th>
                <th scope="col">Email</th>
                <th scope="col">Role</th>
                <th scope="col">Assigned manager</th>
                <th scope="col">Account created</th>
                <th scope="col">Actions</th>
              </tr>
            </thead>
            <tbody>
              {users.map((user) => (
                <tr key={user.id}>
                  <td><strong>{user.full_name?.trim() || 'Unnamed user'}</strong></td>
                  <td>{user.email || 'Unavailable'}</td>
                  <td><span className="role-badge">{ROLE_LABELS[user.role]}</span></td>
                  <td>{user.manager_name || (user.manager_id ? 'Unnamed reviewer' : 'Unassigned')}</td>
                  <td>{formatDate(user.created_at)}</td>
                  <td>
                    <div className="admin-actions">
                      <button type="button" className="history-refresh" disabled={actorId === user.id}
                        aria-label={`Change role for ${userName(user)}`}
                        onClick={() => setEdit({ type: 'role', user })}>
                        Change role
                      </button>
                      <button type="button" className="history-refresh"
                        aria-label={`Assign manager for ${userName(user)}`}
                        onClick={() => setEdit({ type: 'manager', user })}>
                        Assign manager
                      </button>
                    </div>
                  </td>
                </tr>
              ))}
            </tbody>
          </table>
        </div>
      )}
      {!loading && !error && <Pagination offset={offset} limit={PAGE_SIZE} total={data.total}
        onChange={setOffset} label="Users" />}
      {edit?.type === 'role' && <RoleDialog user={edit.user} onSaved={onSaved} onClose={() => setEdit(null)} />}
      {edit?.type === 'manager' && <ManagerDialog user={edit.user} onSaved={onSaved} onClose={() => setEdit(null)} />}
    </section>
  );
}
