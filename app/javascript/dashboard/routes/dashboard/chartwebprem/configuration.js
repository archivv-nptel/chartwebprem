import Auth from 'dashboard/api/auth';

export async function configurationRequest({
  accountId,
  path,
  method = 'GET',
  body,
  key,
  capability,
  page = 1,
  signal,
}) {
  const session = Auth.getAuthData();
  const headers = { Accept: 'application/json' };
  if (session) {
    ['client', 'uid', 'access-token', 'token-type', 'expiry'].forEach(name => {
      if (session[name]) headers[name] = session[name];
    });
  }
  if (body) headers['Content-Type'] = 'application/json';
  if (capability) headers['X-R22-Capability'] = capability;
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
  return response.status === 204 ? null : response.json();
}
