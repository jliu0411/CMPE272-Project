
import { supabase } from './supabase';

export const API_URL =
  import.meta.env.VITE_API_URL || 'http://localhost:8010';

export async function submitExpense(expense) {
  if (!supabase) {
    throw new Error('Supabase is not configured.');
  }

  // Get the current Supabase authentication session.
  const { data, error: sessionError } =
    await supabase.auth.getSession();

  if (sessionError || !data.session?.access_token) {
    throw new Error('Please sign in before submitting an expense.');
  }

  const token = data.session.access_token;

  // Build the request body, including any uploaded receipt.
  const formData = new FormData();

  formData.append('amount', expense.amount);
  formData.append('currency', expense.currency);
  formData.append('category', expense.category);
  formData.append('expense_date', expense.expense_date);
  formData.append('description', expense.description);

  if (expense.receipt) {
    formData.append('receipt', expense.receipt);
  }

  let response;

  try {
    response = await fetch(`${API_URL}/expenses`, {
      method: 'POST',
      headers: {
        Authorization: `Bearer ${token}`,
      },
      body: formData,
    });
  } catch {
    throw new Error(
      'Cannot connect to the REMS backend. Check that FastAPI is running.'
    );
  }

  if (!response.ok) {
    let message = `Submission failed (${response.status}).`;

    try {
      const errorData = await response.json();

      if (typeof errorData.detail === 'string') {
        message = errorData.detail;
      } else if (typeof errorData.message === 'string') {
        message = errorData.message;
      }
    } catch {
      // Keep the default error message if the response is not JSON.
    }

    throw new Error(message);
  }

  return await response.json();
}


export async function getExpenses() {
  if (!supabase) {
    throw new Error('Supabase is not configured.');
  }

  const { data, error } = await supabase.auth.getSession();

  if (error || !data.session?.access_token) {
    throw new Error('You must be signed in to view expenses.');
  }

  let response;

  try {
    response = await fetch(`${API_URL}/expenses`, {
      method: 'GET',
      headers: {
        Authorization: `Bearer ${data.session.access_token}`,
      },
    });
  } catch {
    throw new Error(
      'Cannot connect to the REMS backend. Make sure FastAPI is running.'
    );
  }

  if (!response.ok) {
    if (response.status === 401 || response.status === 403) {
      throw new Error(
        'Your session is invalid or you do not have permission.'
      );
    }

    throw new Error(
      `Failed to load expenses (${response.status}).`
    );
  }

  const result = await response.json();

  return result.expenses || [];
}

export async function authenticatedRequest(path, { query = {}, method = 'GET', body, signal } = {}) {
  if (!supabase) {
    throw new Error('Supabase is not configured.');
  }

  const { data, error } = await supabase.auth.getSession();
  if (error || !data.session?.access_token) {
    throw new Error('Your session has expired. Sign in again.');
  }

  const params = new URLSearchParams();
  for (const [key, value] of Object.entries(query)) {
    if (value !== '' && value != null) params.set(key, value);
  }
  const url = `${API_URL}${path}${params.size ? `?${params}` : ''}`;
  const headers = { Authorization: `Bearer ${data.session.access_token}` };
  if (body !== undefined) headers['Content-Type'] = 'application/json';

  let response;
  try {
    response = await fetch(url, {
      method, headers, body: body === undefined ? undefined : JSON.stringify(body), signal,
    });
  } catch (err) {
    if (signal?.aborted) throw err;
    throw new Error('Cannot connect to the REMS backend. Try again.');
  }

  if (response.status === 401) {
    throw new Error('Your session has expired. Sign in again.');
  }
  const result = await response.json().catch(() => null);
  if (!response.ok) {
    if (typeof result?.detail === 'string') throw new Error(result.detail);
    if (response.status === 422) throw new Error('Some values are invalid. Check the form and try again.');
    throw new Error('The REMS request failed. Try again.');
  }
  if (!result) throw new Error('The REMS backend returned an incomplete response.');
  return result;
}

export function adminRequest(path, options) {
  return authenticatedRequest(`/admin${path}`, options);
}


export async function extractReceipt(receipt) {
  if (!supabase) {
    throw new Error('Supabase is not configured.');
  }

  const { data, error } =
    await supabase.auth.getSession();

  if (error || !data.session?.access_token) {
    throw new Error('Your session has expired. Sign in again.');
  }

  const formData = new FormData();
  formData.append('receipt', receipt);

  const response = await fetch(
    `${API_URL}/ai/receipts/extract`,
    {
      method: 'POST',
      headers: {
        Authorization: `Bearer ${data.session.access_token}`,
      },
      body: formData,
    }
  );

  const result = await response.json().catch(() => null);

  if (!response.ok) {
    throw new Error(
      result?.detail ||
      'Unable to extract receipt fields.'
    );
  }

  return result;
}

export function suggestExpenseCategory({
  description,
  merchant,
}) {
  return authenticatedRequest(
    '/ai/category-suggestion',
    {
      method: 'POST',
      body: {
        description,
        merchant,
      },
    }
  );
}

export function recordCategoryFeedback(suggestionId, response) {
  return authenticatedRequest(
    `/ai/category-suggestions/${encodeURIComponent(suggestionId)}/feedback`,
    {
      method: 'POST',
      body: { response },
    }
  );
}
