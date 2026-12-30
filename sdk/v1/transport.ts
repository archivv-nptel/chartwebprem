export async function post<T>(
  origin: string,
  key: string,
  path: string,
  payload: unknown
): Promise<T> {
  const url = new URL(origin);
  if (url.protocol !== 'https:' || url.username || url.password || url.origin !== origin)
    throw new Error('Expected a secure origin');
  const response = await fetch(new URL(path, origin), {
    method: 'POST', redirect: 'error', cache: 'no-store',
    signal: AbortSignal.timeout(5000), credentials: 'omit',
    headers: { Authorization: 'Bearer ' + key, 'Content-Type': 'application/json' },
    body: JSON.stringify(payload),
  });
  if (response.status !== 200) throw new Error('Account gateway HTTP ' + response.status);
  return response.json();
}
