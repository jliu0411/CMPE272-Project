import { useEffect, useState } from 'react';

export function useApiData(request, path, query, revision) {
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
