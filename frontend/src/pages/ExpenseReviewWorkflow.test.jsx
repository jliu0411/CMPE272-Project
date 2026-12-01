import { render, screen, within } from '@testing-library/react';
import userEvent from '@testing-library/user-event';
import App from '../App';

const { auth, pendingQueue, exclude } = vi.hoisted(() => ({
  auth: { user: { id: 'employee', email: 'employee@example.test' }, profile: {}, loading: false },
  pendingQueue: { expenses: [] },
  exclude: vi.fn(),
}));

vi.mock('../context/AuthContext', () => ({
  AuthProvider: ({ children }) => children,
  useAuth: () => auth,
}));

vi.mock('../services/supabase', () => {
  const query = {
    select: () => query,
    eq: () => query,
    neq: (...params) => { exclude(...params); return query; },
    order: async () => ({ data: pendingQueue.expenses }),
  };
  return {
    isConfigured: true,
    supabase: {
      from: () => query,
      auth: { getSession: async () => ({ data: { session: { access_token: 'test-jwt' } } }) },
    },
  };
});

const expense = {
  id: 'expense', category: 'Meals', amount: '25.05', currency: 'USD',
  expense_date: '2025-01-01', description: 'Client visit lunch', status: 'rejected',
  rejection_reason: 'Business purpose was missing.', review_request: null,
};
const note = 'This meal was part of the client visit.';
let fetchApi;

function response(body, status = 200) {
  return Promise.resolve({ ok: status < 400, status, json: async () => body });
}

beforeAll(() => {
  HTMLDialogElement.prototype.showModal ??= function showModal() { this.open = true; };
  HTMLDialogElement.prototype.close ??= function close() { this.open = false; };
});

beforeEach(() => {
  window.history.replaceState({}, '', '/expenses');
  auth.profile = { role: 'employee', full_name: 'Jamie Employee' };
  pendingQueue.expenses = [];
  exclude.mockClear();
  let submittedRequest = null;
  let reviewDecision = null;
  fetchApi = vi.fn((url, options) => {
    const { pathname } = new URL(url);
    if (pathname === '/expenses') {
      return response({ expenses: [
        { ...expense, status: reviewDecision?.expense_status || expense.status, review_request: submittedRequest },
        { ...expense, id: 'pending', description: 'Pending test expense', status: 'pending' },
      ] });
    }
    if (pathname === '/expenses/expense/review-request' && options.method === 'POST') {
      submittedRequest = {
        expense_id: 'expense', reason: JSON.parse(options.body).reason, created_at: '2025-01-02T12:00:00Z',
      };
      return response(submittedRequest, 201);
    }
    if (pathname === '/review-requests') {
      return response({
        total: 1,
        review_requests: [{
          ...expense, expense_id: 'expense', employee_name: 'Jamie Employee',
          reason: note, created_at: '2025-01-02T12:00:00Z',
          can_decide: !reviewDecision, ...reviewDecision,
        }],
      });
    }
    if (pathname === '/review-requests/expense' && options.method === 'PATCH') {
      const { decision, reason } = JSON.parse(options.body);
      reviewDecision = {
        expense_id: 'expense', decision, decision_reason: reason, decided_at: '2025-01-03T12:00:00Z',
        expense_status: decision === 'approved' ? 'approved' : 'rejected',
      };
      submittedRequest = { reason: note, created_at: '2025-01-02T12:00:00Z', ...reviewDecision };
      return response(reviewDecision);
    }
    throw new Error(`Unexpected request to ${pathname}`);
  });
  vi.stubGlobal('fetch', fetchApi);
});

afterEach(() => vi.unstubAllGlobals());

test('an employee can request review and see the saved request in Expense History', async () => {
  const user = userEvent.setup();
  render(<App />);

  const button = await screen.findByRole('button', { name: 'Request review' });
  const pending = screen.getByRole('row', { name: /Pending test expense/ });
  expect(within(pending).queryByRole('button', { name: 'Request review' })).not.toBeInTheDocument();
  await user.click(button);
  const dialog = within(screen.getByRole('dialog', { name: 'Request a review' }));
  expect(dialog.getByText(expense.rejection_reason)).toBeVisible();
  await user.click(dialog.getByRole('button', { name: 'Submit review request' }));
  expect(dialog.getByRole('alert')).toHaveTextContent('Enter a reason');

  await user.type(dialog.getByLabelText('Reason for review'), `  ${note}  `);
  await user.click(dialog.getByRole('button', { name: 'Submit review request' }));
  expect(await screen.findByRole('status')).toHaveTextContent('Review request submitted.');
  const post = fetchApi.mock.calls.find(([, options]) => options.method === 'POST')[1];
  expect(post.headers.Authorization).toBe('Bearer test-jwt');
  expect(JSON.parse(post.body)).toEqual({ reason: note });

  await user.click(screen.getByRole('button', { name: 'Refresh' }));
  const savedButton = await screen.findByRole('button', { name: 'Review requested' });
  expect(within(savedButton.closest('tr')).getByText('Rejected')).toBeVisible();
  await user.click(savedButton);
  const saved = within(screen.getByRole('dialog', { name: 'Review request submitted' }));
  expect(saved.getByText(note)).toBeVisible();
  expect(saved.queryByRole('button', { name: 'Submit review request' })).not.toBeInTheDocument();
});

test.each(['manager', 'admin'])('the %s pending queue displays expenses with no assigned reviewer', async (role) => {
  window.history.replaceState({}, '', '/approvals');
  auth.profile = { role, full_name: 'Morgan Reviewer' };
  pendingQueue.expenses = [{ ...expense, status: 'pending', receipts: [] }];
  render(<App />);

  const card = within(await screen.findByRole('article', { name: 'Meals' }));
  expect(card.getByRole('button', { name: 'Approve' })).toBeVisible();
  expect(exclude).toHaveBeenCalledWith('employee_id', auth.user.id);
});

test.each(['manager', 'admin'])('a %s can open the review request queue from Approvals', async (role) => {
  const user = userEvent.setup();
  window.history.replaceState({}, '', '/approvals');
  auth.profile = { role, full_name: 'Morgan Reviewer' };
  render(<App />);

  await user.click(await screen.findByRole('button', { name: 'Review requests' }));
  const queue = within(await screen.findByRole('region', { name: 'Review requests for rejected expenses' }));
  expect(await queue.findByText(note)).toBeVisible();
  expect(queue.getByText(expense.rejection_reason)).toBeVisible();
  const request = fetchApi.mock.calls.find(([url]) => new URL(url).pathname === '/review-requests');
  expect(request[1].headers.Authorization).toBe('Bearer test-jwt');
});

test('a manager can approve a reviewed expense and the employee sees the outcome', async () => {
  const user = userEvent.setup();
  window.history.replaceState({}, '', '/approvals');
  auth.profile = { role: 'manager', full_name: 'Morgan Reviewer' };
  const managerView = render(<App />);

  await user.click(await screen.findByRole('button', { name: 'Review requests' }));
  await user.click(await screen.findByRole('button', { name: 'Approve expense' }));
  const approval = within(screen.getByRole('dialog', { name: 'Approve expense' }));
  await user.type(approval.getByLabelText('Approval note (optional)'), 'Business purpose confirmed.');
  await user.click(approval.getByRole('button', { name: 'Approve expense' }));
  expect(await screen.findByText('Review approved')).toBeVisible();
  expect(screen.queryByRole('button', { name: 'Deny review' })).not.toBeInTheDocument();
  const [, options] = fetchApi.mock.calls.find(([, request]) => request.method === 'PATCH');
  expect(options.headers.Authorization).toBe('Bearer test-jwt');
  expect(JSON.parse(options.body)).toEqual({ decision: 'approved', reason: 'Business purpose confirmed.' });

  managerView.unmount();
  window.history.replaceState({}, '', '/expenses');
  auth.profile = { role: 'employee', full_name: 'Jamie Employee' };
  render(<App />);
  const reviewed = await screen.findByRole('button', { name: 'Review approved' });
  expect(within(reviewed.closest('tr')).getByText('Approved')).toBeVisible();
  await user.click(reviewed);
  const outcome = within(screen.getByRole('dialog', { name: 'Review decision' }));
  expect(outcome.getByText('The expense was approved.')).toBeVisible();
  expect(outcome.getByText('Business purpose confirmed.')).toBeVisible();
});

test('a manager can deny a review after entering a reason', async () => {
  const user = userEvent.setup();
  window.history.replaceState({}, '', '/approvals');
  auth.profile = { role: 'manager', full_name: 'Morgan Reviewer' };
  render(<App />);

  await user.click(await screen.findByRole('button', { name: 'Review requests' }));
  await user.click(await screen.findByRole('button', { name: 'Deny review' }));
  const denial = within(screen.getByRole('dialog', { name: 'Deny review' }));
  await user.click(denial.getByRole('button', { name: 'Deny review' }));
  expect(denial.getByRole('alert')).toHaveTextContent('Enter a reason for denying the review.');
  expect(fetchApi.mock.calls.some(([, request]) => request.method === 'PATCH')).toBe(false);

  await user.type(denial.getByLabelText('Denial reason'), 'Still missing documentation.');
  await user.click(denial.getByRole('button', { name: 'Deny review' }));
  expect(await screen.findByText('Review denied')).toBeVisible();
  expect(screen.queryByRole('button', { name: 'Approve expense' })).not.toBeInTheDocument();
  expect(screen.getByText('Still missing documentation.')).toBeVisible();
});
