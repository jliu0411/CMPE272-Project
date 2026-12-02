import { fireEvent, render, screen, within } from '@testing-library/react';
import userEvent from '@testing-library/user-event';
import App from '../App';
import { EXPENSE_CATEGORIES } from '../services/expenseCategories';

const { auth } = vi.hoisted(() => ({
  auth: { user: { id: 'admin', email: 'admin@example.test' }, profile: {}, loading: false },
}));

vi.mock('../context/AuthContext', () => ({
  AuthProvider: ({ children }) => children,
  useAuth: () => auth,
}));

vi.mock('../services/supabase', () => ({
  isConfigured: true,
  supabase: { auth: { getSession: async () => ({ data: { session: { access_token: 'test-jwt' } } }) } },
}));

const employee = {
  id: 'employee', full_name: 'Jamie Employee', email: 'jamie@example.test', role: 'employee',
  manager_id: null, manager_name: null, created_at: '2025-01-01T12:00:00Z',
};
const reviewer = { ...employee, id: 'reviewer', full_name: 'Morgan Reviewer', email: 'morgan@example.test', role: 'manager' };
const stats = {
  total_users: 6, total_employees: 3, total_managers: 2, total_expenses: 10,
  pending: 4, approved: 5, rejected: 1,
  amounts: [{ currency: 'USD', approved_amount: '332.40', pending_amount: '120.05' }],
};
const usdSpending = {
  currency: 'USD', expense_count: 4, approved_count: 1, pending_count: 2, rejected_count: 1,
  approved_amount: '20.05', pending_amount: '1.00',
  rejected_amount: '9.75', total_amount: '30.80',
};
const eurSpending = {
  currency: 'EUR', expense_count: 1, approved_count: 1, pending_count: 0, rejected_count: 0,
  approved_amount: '5.00', pending_amount: '0.00',
  rejected_amount: '0.00', total_amount: '5.00',
};
const spendingReport = {
  totals: [eurSpending, usdSpending],
  by_category: [{ ...usdSpending, category: 'Meals' }, { ...eurSpending, category: 'Travel' }],
  by_month: [{ ...eurSpending, month: '2025-02-01' }, { ...usdSpending, month: '2025-01-01' }],
};

let users;
let policies;
let fetchApi;

function response(body, status = 200) {
  return Promise.resolve({ ok: status < 400, status, json: async () => body });
}

function completePolicySet() {
  return ['employee', 'manager', 'admin'].flatMap((role) => EXPENSE_CATEGORIES.map((category) => ({
    id: `${role}-${category}`, role, category, max_amount: '50.00', receipt_required: true, active: true,
  })));
}

beforeAll(() => {
  // The test DOM lacks the native modal methods.
  HTMLDialogElement.prototype.showModal ??= function showModal() { this.open = true; };
  HTMLDialogElement.prototype.close ??= function close() { this.open = false; };
});

beforeEach(() => {
  window.history.replaceState({}, '', '/admin');
  auth.profile = { role: 'admin', full_name: 'Alex Admin' };
  users = [employee, reviewer];
  policies = [];
  fetchApi = vi.fn((url, options) => {
    const { pathname, searchParams } = new URL(url);
    const payload = options.body ? JSON.parse(options.body) : null;
    if (pathname === '/admin/dashboard') return response(stats);
    if (pathname === '/admin/spending-report') {
      if (searchParams.get('start_date') === '2025-02-01') {
        return response({
          totals: [eurSpending],
          by_category: spendingReport.by_category.filter((row) => row.currency === 'EUR'),
          by_month: spendingReport.by_month.filter((row) => row.currency === 'EUR'),
        });
      }
      return response(searchParams.has('start_date')
        ? { totals: [], by_category: [], by_month: [] }
        : spendingReport);
    }
    if (pathname === '/admin/users') {
      return response({ users, total: users.length });
    }
    if (pathname === '/admin/users/employee/role') {
      users = users.map((user) => user.id === 'employee' ? { ...user, role: payload.role } : user);
      return response({ id: 'employee', role: payload.role });
    }
    if (pathname === '/admin/policies' && options.method === 'POST') {
      const policy = { id: 'policy', ...payload };
      policies = [...policies, policy];
      return response(policy, 201);
    }
    if (pathname === '/admin/policies/policy' && options.method === 'PATCH') {
      policies = [{ ...policies[0], ...payload }];
      return response(policies[0]);
    }
    if (pathname === '/admin/policies') {
      const offset = Number(searchParams.get('offset') ?? 0);
      const limit = Number(searchParams.get('limit') ?? 25);
      return response({ policies: policies.slice(offset, offset + limit), total: policies.length });
    }
    if (pathname === '/admin/expenses') {
      return response({
        categories: ['Meals'], total: 26,
        expenses: [{
          id: 'expense', employee_name: employee.full_name, manager_name: reviewer.full_name,
          category: 'Meals', amount: '19.25', currency: 'USD', expense_date: '2025-01-01',
          created_at: '2025-01-01T12:00:00Z', status: 'pending',
        }],
      });
    }
    if (pathname === '/admin/expenses/expense/audit-history') {
      return response({
        total: 2,
        events: [
          {
            id: 'reassigned', expense_id: 'expense', action: 'expense_reassigned',
            actor_id: 'admin', actor_name: 'Alex Admin', created_at: '2025-01-02T15:35:10Z',
            assignment: { previous_manager_name: 'Casey Backup', manager_name: 'Morgan Reviewer' },
          },
          {
            id: 'submitted', expense_id: 'expense', action: 'expense_submitted',
            actor_id: 'employee', actor_name: 'Jamie Employee', created_at: '2025-01-01T12:00:00Z',
          },
        ],
      });
    }
    throw new Error(`Unexpected API request for ${pathname}`);
  });
  vi.stubGlobal('fetch', fetchApi);
});

afterEach(() => vi.unstubAllGlobals());

test('shows spending by status, category, and month with currencies kept separate', async () => {
  const user = userEvent.setup();
  render(<App />);

  await user.click(await screen.findByRole('button', { name: 'Reports' }));
  const status = within(await screen.findByRole('table', { name: 'By status' }));
  const usdRow = within(status.getByRole('rowheader', { name: 'USD' }).closest('tr'));
  const [requests, approved, pending, rejected, total] = usdRow.getAllByRole('cell');
  expect(requests).toHaveTextContent(/^4$/);
  expect(total).toHaveTextContent('$30.80');
  expect(within(approved).getByText('$20.05')).toBeVisible();
  expect(within(approved).getByText('1 request')).toBeVisible();
  expect(within(pending).getByText('$1.00')).toBeVisible();
  expect(within(pending).getByText('2 requests')).toBeVisible();
  expect(within(rejected).getByText('$9.75')).toBeVisible();
  expect(within(rejected).getByText('1 request')).toBeVisible();
  expect(status.getByRole('rowheader', { name: 'EUR' })).toBeVisible();
  const category = within(screen.getByRole('table', { name: 'By category' }));
  expect(category.getByRole('rowheader', { name: 'Meals' })).toBeVisible();
  const month = within(screen.getByRole('table', { name: 'By month' }));
  expect(month.getByRole('rowheader', { name: 'Feb 2025' })).toBeVisible();
  expect(month.getByRole('rowheader', { name: 'Jan 2025' })).toBeVisible();
});

test('validates and applies the spending report date range and clears it', async () => {
  const user = userEvent.setup();
  render(<App />);
  await user.click(await screen.findByRole('button', { name: 'Reports' }));
  await screen.findByRole('table', { name: 'By status' });

  fireEvent.change(screen.getByLabelText('Start date'), { target: { value: '2024-12-31' } });
  fireEvent.change(screen.getByLabelText('End date'), { target: { value: '2024-12-01' } });
  await user.click(screen.getByRole('button', { name: 'Apply dates' }));
  expect(screen.getByRole('alert')).toHaveTextContent('Start date must be on or before end date.');
  const reportRequests = () => fetchApi.mock.calls
    .map(([url]) => new URL(url))
    .filter((url) => url.pathname === '/admin/spending-report');
  expect(reportRequests()).toHaveLength(1);

  fireEvent.change(screen.getByLabelText('Start date'), { target: { value: '2024-11-01' } });
  await user.click(screen.getByRole('button', { name: 'Apply dates' }));
  expect(await screen.findByText('No expenses found for this period.')).toBeVisible();
  expect(Object.fromEntries(reportRequests().at(-1).searchParams)).toEqual({
    start_date: '2024-11-01', end_date: '2024-12-01',
  });

  fireEvent.change(screen.getByLabelText('End date'), { target: { value: '2025-02-28' } });
  fireEvent.change(screen.getByLabelText('Start date'), { target: { value: '2025-02-01' } });
  await user.click(screen.getByRole('button', { name: 'Apply dates' }));
  const filteredStatus = within(await screen.findByRole('table', { name: 'By status' }));
  expect(filteredStatus.getAllByText('0 requests')).toHaveLength(2);
  expect(filteredStatus.queryByRole('rowheader', { name: 'USD' })).not.toBeInTheDocument();

  await user.click(screen.getByRole('button', { name: 'Clear dates' }));
  expect(await screen.findByRole('table', { name: 'By status' })).toBeVisible();
  expect(reportRequests().at(-1).search).toBe('');
});

test('renders user counts in Users and refreshes them', async () => {
  const user = userEvent.setup();
  render(<App />);

  expect(await screen.findByRole('heading', { name: 'Administration', level: 1 })).toBeVisible();
  expect(screen.getByRole('link', { name: 'Administration' })).toBeVisible();
  const usersPanel = within(screen.getByRole('region', { name: 'User management' }));
  expect((await usersPanel.findByText('Registered users')).nextElementSibling).toHaveTextContent('6');
  expect(usersPanel.getByText('Employees').nextElementSibling).toHaveTextContent('3');
  expect(usersPanel.getByText('Managers').nextElementSibling).toHaveTextContent('2');
  await user.click(screen.getByRole('button', { name: 'Refresh' }));
  expect(await usersPanel.findByText('Registered users')).toBeVisible();
  const calls = fetchApi.mock.calls.filter(([url]) => url.endsWith('/admin/dashboard'));
  expect(calls).toHaveLength(2);
  expect(calls[0][1].headers.Authorization).toBe('Bearer test-jwt');

  await user.click(screen.getByRole('button', { name: 'Reports' }));
  expect(screen.queryByText('Registered users')).not.toBeInTheDocument();
});

test.each(['employee', 'manager'])('%s is redirected away from the admin route', async (role) => {
  auth.profile = { role, full_name: 'Jamie Employee' };
  render(<App />);
  expect(await screen.findByRole('heading', { name: /Welcome back/ })).toBeVisible();
  expect(window.location.pathname).toBe('/dashboard');
  expect(screen.queryByRole('link', { name: 'Administration' })).not.toBeInTheDocument();
  expect(fetchApi).not.toHaveBeenCalled();
});

test('confirms a role change and refreshes the user table', async () => {
  const user = userEvent.setup();
  render(<App />);
  await user.click(await screen.findByRole('button', { name: 'Change role for Jamie Employee' }));
  const dialog = screen.getByRole('dialog', { name: 'Change role for Jamie Employee' });
  await user.selectOptions(within(dialog).getByLabelText('Application role'), 'manager');
  await user.click(within(dialog).getByRole('button', { name: 'Confirm role change' }));

  expect(await screen.findByText('Jamie Employee now has the Manager role.')).toBeVisible();
  const row = await screen.findByRole('row', { name: /Jamie Employee/ });
  expect(within(row).getByText('Manager', { selector: 'span' })).toBeVisible();
});

test('manages user roles without individual reviewer assignments', async () => {
  render(<App />);
  const row = await screen.findByRole('row', { name: /Jamie Employee/ });
  expect(within(row).getByRole('button', { name: 'Change role for Jamie Employee' })).toBeVisible();
  expect(within(row).queryByRole('button', { name: /Assign manager/ })).not.toBeInTheDocument();
});

test('validates policy form amounts and saves a new policy and its deactivation', async () => {
  const user = userEvent.setup();
  render(<App />);
  await user.click(await screen.findByRole('button', { name: 'Policies' }));
  await user.click(await screen.findByRole('button', { name: 'New policy' }));
  const dialog = screen.getByRole('dialog', { name: 'Create reimbursement policy' });
  const amount = within(dialog).getByLabelText('Maximum amount (USD)');
  await user.selectOptions(within(dialog).getByLabelText('Expense category'), 'Meals');
  await user.type(amount, '100.001');
  await user.click(within(dialog).getByRole('button', { name: 'Create policy' }));
  expect(within(dialog).getByRole('alert')).toHaveTextContent('up to two decimal places');
  expect(fetchApi.mock.calls.some(([, options]) => options.method === 'POST')).toBe(false);

  await user.clear(amount);
  await user.type(amount, '100.05');
  await user.click(within(dialog).getByRole('button', { name: 'Create policy' }));
  expect(await screen.findByText('Policy created.')).toBeVisible();
  expect(await screen.findByText('$100.05')).toBeVisible();

  await user.click(screen.getByRole('button', { name: 'Edit Employee Meals policy ($100.05)' }));
  const editDialog = screen.getByRole('dialog', { name: 'Edit reimbursement policy' });
  await user.click(within(editDialog).getByLabelText('Active policy'));
  await user.click(within(editDialog).getByRole('button', { name: 'Save policy' }));
  expect(await screen.findByText('Policy updated.')).toBeVisible();
  expect(await screen.findByText('Inactive')).toBeVisible();
  await user.click(screen.getByText('Inactive'));
  await user.click(screen.getByRole('button', { name: 'Edit inactive Employee Meals policy ($100.05)' }));
  expect(within(screen.getByRole('dialog')).getByLabelText('Active policy')).not.toBeChecked();
});

test('hides policy creation when every role and category already has an active rule', async () => {
  const user = userEvent.setup();
  policies = completePolicySet().map((policy) => ({ ...policy, category: policy.category.toLowerCase() }));
  render(<App />);

  await user.click(await screen.findByRole('button', { name: 'Policies' }));
  const existingPolicy = await screen.findByRole('button', { name: 'Edit Employee Meals policy ($50.00)' });
  expect(screen.queryByRole('button', { name: 'New policy' })).not.toBeInTheDocument();
  await user.click(existingPolicy);
  expect(screen.getByRole('dialog', { name: 'Edit reimbursement policy' })).toBeVisible();
});

test('offers only missing active role and category combinations when creating a policy', async () => {
  const user = userEvent.setup();
  policies = completePolicySet().filter(({ id }) => id !== 'employee-Meals');
  policies.find(({ id }) => id === 'manager-Other').active = false;
  render(<App />);

  await user.click(await screen.findByRole('button', { name: 'Policies' }));
  await user.click(await screen.findByRole('button', { name: 'New policy' }));
  const dialog = within(screen.getByRole('dialog', { name: 'Create reimbursement policy' }));
  const role = dialog.getByLabelText('Application role');
  const category = dialog.getByLabelText('Expense category');
  expect(within(role).getAllByRole('option').map((option) => option.value)).toEqual(['employee', 'manager']);
  expect(within(category).getAllByRole('option').map((option) => option.value)).toEqual(['', 'Meals']);

  await user.selectOptions(category, 'Meals');
  await user.selectOptions(role, 'manager');
  expect(category).toHaveValue('');
  expect(within(category).getAllByRole('option').map((option) => option.value)).toEqual(['', 'Other']);
});

test('compares role caps and receipt rules by category across policy pages', async () => {
  const user = userEvent.setup();
  const mealsPolicy = { category: 'Meals', active: true, receipt_required: true };
  policies = [
    { ...mealsPolicy, id: 'admin-meals', role: 'admin', max_amount: '200.00' },
    { ...mealsPolicy, id: 'employee-meals', role: 'employee', max_amount: '50.00' },
    { ...mealsPolicy, id: 'employee-equipment', role: 'employee', category: 'Equipment', max_amount: '300.00' },
    ...Array.from({ length: 97 }, (_, index) => ({
      ...mealsPolicy, id: `inactive-${index}`, role: 'employee', category: 'Travel',
      active: false, max_amount: '75.00',
    })),
    { ...mealsPolicy, id: 'manager-meals', role: 'manager', category: 'meals',
      max_amount: '100.00', receipt_required: false },
  ];

  render(<App />);
  await user.click(await screen.findByRole('button', { name: 'Policies' }));
  const table = within(await screen.findByRole('table'));
  expect(table.getAllByRole('columnheader').map((heading) => heading.textContent)).toEqual([
    'Category', 'Employee cap', 'Manager cap', 'Admin cap', 'Receipt required',
  ]);
  expect(table.getAllByRole('rowheader').map((heading) => heading.textContent)).toEqual([
    'Equipment', 'Meals', 'Travel',
  ]);

  const equipment = table.getByRole('rowheader', { name: 'Equipment' }).closest('tr');
  expect(within(equipment).getAllByRole('cell').map((cell) => cell.textContent)).toEqual([
    '$300.00', '—', '—', 'Yes',
  ]);
  const meals = table.getByRole('rowheader', { name: 'Meals' }).closest('tr');
  const [employeeCap, managerCap, adminCap, receipts] = within(meals).getAllByRole('cell');
  expect(employeeCap).toHaveTextContent('$50.00');
  expect(managerCap).toHaveTextContent('$100.00');
  expect(adminCap).toHaveTextContent('$200.00');
  expect(receipts).toHaveTextContent('Employee · Yes');
  expect(receipts).toHaveTextContent('Manager · No');
  expect(receipts).toHaveTextContent('Administrator · Yes');
  await user.click(within(managerCap).getByRole('button', { name: 'Edit Manager Meals policy ($100.00)' }));
  expect(within(screen.getByRole('dialog')).getByLabelText('Application role')).toHaveValue('manager');
});

test('preserves a failed edit and displays the API error', async () => {
  const user = userEvent.setup();
  render(<App />);
  await user.click(await screen.findByRole('button', { name: 'Change role for Jamie Employee' }));
  const dialog = screen.getByRole('dialog');
  await user.selectOptions(within(dialog).getByLabelText('Application role'), 'admin');
  fetchApi.mockImplementationOnce(() => response({ detail: 'Administrator access is required.' }, 403));
  await user.click(within(dialog).getByRole('button', { name: 'Confirm role change' }));

  expect(await within(dialog).findByRole('alert')).toHaveTextContent('Administrator access is required.');
  expect(within(dialog).getByLabelText('Application role')).toHaveValue('admin');
  expect(within(dialog).getByRole('button', { name: 'Confirm role change' })).toBeEnabled();
});

test('forwards expense filters, sort and pagination and displays expense data', async () => {
  const user = userEvent.setup();
  render(<App />);
  await user.click(await screen.findByRole('button', { name: 'Expenses' }));
  expect(await screen.findByText('$19.25')).toBeVisible();
  await user.type(screen.getByLabelText('Search by employee name'), 'Jamie');
  await user.selectOptions(screen.getByLabelText('Filter by status'), 'pending');
  await user.selectOptions(screen.getByLabelText('Filter by category'), 'Meals');
  await user.selectOptions(screen.getByLabelText('Sort by'), 'amount_desc');
  await user.click(await screen.findByRole('button', { name: 'Next' }));

  expect(await screen.findByText('26–26 of 26')).toBeVisible();
  const [url] = fetchApi.mock.calls.at(-1);
  expect(Object.fromEntries(new URL(url).searchParams)).toEqual({
    search: 'Jamie', status: 'pending', category: 'Meals', sort: 'amount_desc', offset: '25', limit: '25',
  });
});

test('opens the selected expense audit history and shows reassignment details', async () => {
  const user = userEvent.setup();
  render(<App />);
  await user.click(await screen.findByRole('button', { name: 'Expenses' }));

  await user.click(await screen.findByRole('button', { name: 'View audit history for Jamie Employee, Meals' }));
  const history = within(screen.getByRole('dialog', { name: 'Expense audit history' }));
  const entries = within(await history.findByRole('list')).getAllByRole('listitem');
  expect(entries).toHaveLength(2);
  expect(entries[0]).toHaveTextContent('Reviewer reassigned');
  expect(entries[0]).toHaveTextContent('Alex Admin');
  expect(entries[0]).toHaveTextContent('Casey Backup');
  expect(entries[0]).toHaveTextContent('Morgan Reviewer');
  expect(entries[0].querySelector('time')).toHaveAttribute('dateTime', '2025-01-02T15:35:10Z');
  expect(entries[1]).toHaveTextContent('Expense submitted');
  expect(entries[1]).toHaveTextContent('Jamie Employee');
  const request = fetchApi.mock.calls.find(([url]) => url.includes('/expenses/expense/audit-history'));
  expect(request[1].headers.Authorization).toBe('Bearer test-jwt');

  await user.click(history.getByRole('button', { name: 'Close' }));
  expect(screen.queryByRole('dialog', { name: 'Expense audit history' })).not.toBeInTheDocument();
});

describe('AI feedback tab', () => {
  async function openFeedback(metrics, status = 200) {
    const existingHandler = fetchApi.getMockImplementation();
    fetchApi.mockImplementation((url, options) => {
      if (new URL(url).pathname === '/admin/category-feedback-metrics') {
        return response(metrics, status);
      }
      return existingHandler(url, options);
    });

    const user = userEvent.setup();
    render(<App />);
    await user.click(await screen.findByRole('button', { name: 'AI feedback' }));
  }

  test('shows zero counts and explains that nobody has responded', async () => {
    await openFeedback({ issued: 0, accepted: 0, dismissed: 0 });

    const panel = within(await screen.findByRole('region', {
      name: 'AI category suggestion feedback',
    }));
    expect(panel.getByText('No employee feedback yet.')).toBeVisible();
    expect(panel.getAllByText('0')).toHaveLength(3);
  });

  test('shows each count and calculates acceptance among responses', async () => {
    await openFeedback({ issued: 8, accepted: 3, dismissed: 1 });

    const panel = within(await screen.findByRole('region', {
      name: 'AI category suggestion feedback',
    }));
    for (const [label, count] of [
      ['Suggestions issued', '8'],
      ['Accepted', '3'],
      ['Dismissed', '1'],
    ]) {
      expect(panel.getByText(label).nextElementSibling).toHaveTextContent(count);
    }
    expect(panel.getByText('75% of employee responses accepted the suggestion.')).toBeVisible();
  });

  test('shows an unavailable message when the metrics request fails', async () => {
    await openFeedback({ detail: 'Metrics unavailable' }, 503);

    expect(await screen.findByRole('alert')).toHaveTextContent(/feedback is unavailable/i);
    expect(screen.queryByText('No employee feedback yet.')).toBeNull();
    expect(screen.queryByText('Suggestions issued')).toBeNull();
  });
});
