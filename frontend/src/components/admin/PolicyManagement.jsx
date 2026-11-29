import { useState } from 'react';
import { Pencil } from 'lucide-react';
import { adminRequest } from '../../services/api';
import { EXPENSE_CATEGORIES } from '../../services/expenseCategories';
import { AdminDialog, DataStatus } from './AdminControls';
import { ROLE_LABELS, formatMoney, useAdminData } from './adminData';

const NEW_POLICY = {
  role: 'employee', category: '', max_amount: '', receipt_required: true, active: true,
};
const CAP_COLUMNS = [
  ['employee', 'Employee cap'],
  ['manager', 'Manager cap'],
  ['admin', 'Admin cap'],
];

async function fetchPolicies(path, { signal }) {
  const policies = [];
  let total;
  do {
    const page = await adminRequest(path, { query: { offset: policies.length, limit: 100 }, signal });
    if (!page.policies.length) break;
    policies.push(...page.policies);
    total = page.total;
  } while (policies.length < total);
  return policies;
}

function groupByCategory(policies) {
  const categories = new Map();
  for (const policy of policies) {
    const key = policy.category.toLowerCase();
    if (!categories.has(key)) {
      const label = EXPENSE_CATEGORIES.find((category) => category.toLowerCase() === key);
      categories.set(key, { label: label || policy.category, employee: [], manager: [], admin: [] });
    }
    categories.get(key)[policy.role].push(policy);
  }
  return [...categories.values()].sort((left, right) => left.label.localeCompare(right.label));
}

function getPolicyCreationOptions(categories) {
  const byLabel = new Map(categories.map((category) => [category.label, category]));
  const options = CAP_COLUMNS.map(([role]) => [
    role, EXPENSE_CATEGORIES.filter((category) => !byLabel.get(category)?.[role].some((policy) => policy.active)),
  ]);
  return new Map(options.filter(([, missing]) => missing.length > 0));
}

function PolicyDialog({ policy, creationOptions, onClose, onSaved }) {
  const roles = policy ? Object.keys(ROLE_LABELS) : [...creationOptions.keys()];
  const [draft, setDraft] = useState(policy || { ...NEW_POLICY, role: roles[0] });
  const categories = policy
    ? [...new Set([...EXPENSE_CATEGORIES, policy.category])]
    : creationOptions.get(draft.role);

  function change(event) {
    const { name, type, checked, value } = event.target;
    setDraft((current) => {
      const next = { ...current, [name]: type === 'checkbox' ? checked : value };
      if (!policy && name === 'role' && !creationOptions.get(value).includes(current.category)) {
        next.category = '';
      }
      return next;
    });
  }

  async function save() {
    if (!draft.category) throw new Error('Choose an expense category.');
    const amount = draft.max_amount.trim();
    if (!/^\d{1,10}(\.\d{1,2})?$/.test(amount)) {
      throw new Error('Enter a limit from $0.00 to $9,999,999,999.99 with up to two decimal places.');
    }
    const fields = Object.keys(NEW_POLICY);
    const values = { ...draft, max_amount: amount };
    const changes = Object.fromEntries(fields.filter((key) => !policy || values[key] !== policy[key])
      .map((key) => [key, values[key]]));
    if (policy && !Object.keys(changes).length) throw new Error('Change at least one field before saving.');

    await adminRequest(policy ? `/policies/${policy.id}` : '/policies', {
      method: policy ? 'PATCH' : 'POST', body: changes,
    });
    onSaved(policy ? 'Policy updated.' : 'Policy created.');
  }

  return (
    <AdminDialog title={policy ? 'Edit reimbursement policy' : 'Create reimbursement policy'}
      submitLabel={policy ? 'Save policy' : 'Create policy'} onClose={onClose} onSubmit={save}>
      <div className="admin-fields">
        <label className="admin-field">
          Application role
          <select name="role" value={draft.role} onChange={change}>
            {roles.map((role) => (
              <option key={role} value={role}>{ROLE_LABELS[role]}</option>
            ))}
          </select>
        </label>
        <label className="admin-field">
          Expense category
          <select name="category" value={draft.category} onChange={change}>
            <option value="">Choose a category</option>
            {categories.map((category) => <option key={category}>{category}</option>)}
          </select>
        </label>
        <label className="admin-field">
          Maximum amount (USD)
          <input name="max_amount" inputMode="decimal" value={draft.max_amount} onChange={change} />
        </label>
      </div>
      <div className="admin-checks">
        <label><input type="checkbox" name="receipt_required" checked={draft.receipt_required} onChange={change} /> Receipt required</label>
        <label><input type="checkbox" name="active" checked={draft.active} onChange={change} /> Active policy</label>
      </div>
      <p className="muted">Policy changes apply to future submissions.</p>
    </AdminDialog>
  );
}

function EditCap({ policy, category, onEdit }) {
  const amount = formatMoney(policy.max_amount);
  const label = `Edit ${policy.active ? '' : 'inactive '}${ROLE_LABELS[policy.role]} ${category} policy (${amount})`;
  return (
    <button type="button" className="history-refresh policy-cap" aria-label={label}
      onClick={() => onEdit(policy)}>
      {amount}
      <Pencil size={14} aria-hidden="true" />
    </button>
  );
}

function PolicyCap({ policies, category, onEdit }) {
  const active = policies.find((policy) => policy.active);
  const inactive = policies.filter((policy) => !policy.active);
  return (
    <td>
      {active
        ? <EditCap policy={active} category={category} onEdit={onEdit} />
        : <span className="muted" aria-label="No active policy">—</span>}
      {!!inactive.length && (
        <details className="policy-inactive">
          <summary>{inactive.length === 1 ? 'Inactive' : `Inactive (${inactive.length})`}</summary>
          <ul>
            {inactive.map((policy) => (
              <li key={policy.id}><EditCap policy={policy} category={category} onEdit={onEdit} /></li>
            ))}
          </ul>
        </details>
      )}
    </td>
  );
}

function ReceiptRequirement({ category }) {
  const active = CAP_COLUMNS.flatMap(([role]) => category[role].filter((policy) => policy.active));
  if (!active.length) return <span className="muted" aria-label="No active receipt rule">—</span>;

  const required = active[0].receipt_required;
  if (active.every((policy) => policy.receipt_required === required)) return required ? 'Yes' : 'No';

  return (
    <ul className="policy-receipt-rules">
      {active.map((policy) => (
        <li key={policy.id}>{ROLE_LABELS[policy.role]} · {policy.receipt_required ? 'Yes' : 'No'}</li>
      ))}
    </ul>
  );
}

export default function PolicyManagement({ revision, onSaved }) {
  const [edit, setEdit] = useState(null);
  const { data, loading, error } = useAdminData('/policies', undefined, revision, fetchPolicies);
  const categories = groupByCategory(data || []);
  const creationOptions = data && getPolicyCreationOptions(categories);

  return (
    <section className="admin-panel" aria-labelledby="admin-policies-title">
      <div className="admin-heading">
        <h2 id="admin-policies-title">Reimbursement policies</h2>
        {creationOptions?.size > 0 && (
          <button type="button" className="primary-button" onClick={() => setEdit({ creationOptions })}>
            New policy
          </button>
        )}
      </div>
      <DataStatus loading={loading} error={error} empty={!categories.length} label="reimbursement policies" />
      {!!categories.length && (
        <div className="history-table-scroll" tabIndex={0} role="region" aria-label="Reimbursement policies table">
          <table className="history-table">
            <thead>
              <tr>
                <th scope="col">Category</th>
                {CAP_COLUMNS.map(([role, label]) => <th scope="col" key={role}>{label}</th>)}
                <th scope="col">Receipt required</th>
              </tr>
            </thead>
            <tbody>
              {categories.map((category) => (
                <tr key={category.label}>
                  <th scope="row">{category.label}</th>
                  {CAP_COLUMNS.map(([role]) => (
                    <PolicyCap key={role} policies={category[role]} category={category.label}
                      onEdit={(policy) => setEdit({ policy })} />
                  ))}
                  <td><ReceiptRequirement category={category} /></td>
                </tr>
              ))}
            </tbody>
          </table>
        </div>
      )}
      {edit && <PolicyDialog policy={edit.policy} creationOptions={edit.creationOptions}
        onClose={() => setEdit(null)} onSaved={onSaved} />}
    </section>
  );
}
