import { render, screen } from '@testing-library/react';
import userEvent from '@testing-library/user-event';
import { describe, expect, it, vi } from 'vitest';

import ExpenseForm from './ExpenseForm';
import {
  extractReceipt,
  submitExpense,
  suggestExpenseCategory,
} from '../services/api';

vi.mock('../services/api', () => ({
  extractReceipt: vi.fn(),
  submitExpense: vi.fn(),
  suggestExpenseCategory: vi.fn(),
}));

describe('ExpenseForm', () => {
  it('shows an error when the API rejects the submission', async () => {
  const user = userEvent.setup();

  submitExpense.mockRejectedValue(
    new Error('Unable to submit expense.')
  );

  render(<ExpenseForm />);

  await user.type(screen.getByLabelText(/amount/i), '25.50');

  await user.selectOptions(
    screen.getByLabelText(/category/i),
    'Meals'
  );

  await user.type(
    screen.getByLabelText(/expense date/i),
    '2025-01-01'
  );

  await user.type(
    screen.getByLabelText(/description/i),
    'Team lunch'
  );

  await user.click(
    screen.getByRole('button', { name: /submit expense/i })
  );

  expect(
    await screen.findByRole('alert')
  ).toHaveTextContent(/unable to submit expense/i);
});

  it('submits a valid expense successfully', async () => {
    const user = userEvent.setup();

    submitExpense.mockResolvedValue({
      status: 'pending',
    });

    render(<ExpenseForm />);

    await user.type(screen.getByLabelText(/amount/i), '25.50');
    await user.selectOptions(
      screen.getByLabelText(/category/i),
      'Meals'
    );
    await user.type(
      screen.getByLabelText(/expense date/i),
      '2025-01-01'
    );
    await user.type(
      screen.getByLabelText(/description/i),
      'Team lunch'
    );

    await user.click(
      screen.getByRole('button', { name: /submit expense/i })
    );

    expect(submitExpense).toHaveBeenCalledWith(
      expect.objectContaining({
        amount: '25.50',
        currency: 'USD',
        category: 'Meals',
        expense_date: '2025-01-01',
        description: 'Team lunch',
        receipt: null,
      })
    );

    expect(
      await screen.findByRole('status')
    ).toHaveTextContent(/submitted successfully/i);
  });
});


it('shows and applies receipt suggestions', async () => {
  const user = userEvent.setup();

  extractReceipt.mockResolvedValue({
    merchant: {
      value: 'Acme Cafe',
      confidence: 0.9,
    },
    expense_date: {
      value: '2025-01-03',
      confidence: 0.9,
    },
    total: {
      value: '24.50',
      confidence: 0.9,
    },
    category: {
      value: 'Meals',
      confidence: 0.8,
    },
    warnings: [],
  });

  render(<ExpenseForm />);

  const file = new File(
    ['receipt content'],
    'receipt.pdf',
    { type: 'application/pdf' }
  );

  await user.upload(
    screen.getByLabelText(/receipt/i),
    file
  );

  await user.click(
    screen.getByRole('button', {
      name: /extract receipt fields/i,
    })
  );

  expect(
    await screen.findByText(/receipt suggestions/i)
  ).toBeInTheDocument();

  await user.click(
    screen.getByRole('button', {
      name: /apply suggestions/i,
    })
  );

  expect(screen.getByLabelText(/amount/i))
    .toHaveValue(24.5);

  expect(screen.getByLabelText(/expense date/i))
    .toHaveValue('2025-01-03');

  expect(screen.getByLabelText(/description/i))
    .toHaveValue('Acme Cafe');
});


it('shows and applies a category suggestion', async () => {
  const user = userEvent.setup();

  suggestExpenseCategory.mockResolvedValue({
    category: 'Meals',
    confidence: 0.9,
    candidates: ['Meals'],
    abstained: false,
    reason: null,
  });

  render(<ExpenseForm />);

  await user.type(
    screen.getByLabelText(/description/i),
    'Lunch at a restaurant'
  );

  await user.click(
    screen.getByRole('button', {
      name: /suggest category/i,
    })
  );

  expect(
    await screen.findByText(/suggested category/i)
  ).toBeInTheDocument();

  await user.click(
    screen.getByRole('button', {
      name: /use suggestion/i,
    })
  );

  expect(
    screen.getByLabelText(/category/i)
  ).toHaveValue('Meals');
});