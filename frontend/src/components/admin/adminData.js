import { useEffect, useState } from 'react';
import { adminRequest } from '../../services/api';

export const PAGE_SIZE = 25;
export const ROLE_LABELS = { employee: 'Employee', manager: 'Manager', admin: 'Administrator' };

export function useAdminData(path, query, revision, request = adminRequest) {
  const [result, setResult] = useState(null);

  useEffect(() => {
    const controller = new AbortController();
    request(path, { query, signal: controller.signal }).then(
      (data) => {
        if (!controller.signal.aborted) setResult({ path, query, revision, data, error: '' });
      },
      (error) => {
        if (!controller.signal.aborted) setResult({ path, query, revision, data: null, error: error.message });
      },
    );
    return () => controller.abort();
  }, [path, query, revision, request]);

  if (result?.path !== path || result.query !== query || result.revision !== revision) {
    return { data: null, error: '', loading: true };
  }
  return { data: result.data, error: result.error, loading: false };
}

export function formatMoney(amount, currency = 'USD') {
  return new Intl.NumberFormat('en-US', {
    style: 'currency', currency, currencyDisplay: currency === 'USD' ? 'symbol' : 'code',
    minimumFractionDigits: 2, maximumFractionDigits: 2,
  }).format(amount);
}

export function formatDate(value) {
  return new Intl.DateTimeFormat('en-US', { dateStyle: 'medium' }).format(new Date(value));
}

export function userName(user) {
  return user.full_name?.trim() || user.email || 'Unnamed user';
}
