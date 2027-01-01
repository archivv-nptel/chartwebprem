import Auth from 'dashboard/api/auth';

export async function configurationRequest({
  accountId,
  path,
  method = 'GET',
  body,
  key,
  page = 1,
  signal,
  pdf = false,
  audioStream = false,
}) {
  const session = Auth.getAuthData();
  const headers = { Accept: pdf ? 'application/pdf' : 'application/json' };
  if (audioStream) headers.Accept = 'application/x-ndjson';
  if (session) {
    ['client', 'uid', 'access-token', 'token-type', 'expiry'].forEach(name => {
      if (session[name]) headers[name] = session[name];
    });
  }
  if (body) headers['Content-Type'] = 'application/json';
  if (key) headers['Idempotency-Key'] = key;
  const query = new URLSearchParams({ account_id: accountId, page });
  const response = await fetch(`/api/v2/chartwebprem/${path}?${query}`, {
    method,
    headers,
    body: body ? JSON.stringify(body) : undefined,
    signal,
    cache: 'no-store',
    redirect: 'error',
  });
  if (!response.ok) {
    const error = new Error(response.statusText);
    error.status = response.status;
    throw error;
  }
  if (response.status === 204) return null;
  if (audioStream) return response.body;
  return pdf ? response.blob() : response.json();
}
