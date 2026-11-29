import { adminRequest } from '../../services/api';
import { useApiData } from '../../services/useApiData';

export const PAGE_SIZE = 25;
export const ROLE_LABELS = { employee: 'Employee', manager: 'Manager', admin: 'Administrator' };

export function useAdminData(path, query, revision, request = adminRequest) {
  return useApiData(request, path, query, revision);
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
