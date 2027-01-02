const database = 'chartwebprem-replies-v1';
const encoder = new TextEncoder();

function openStore() {
  return new Promise((resolve, reject) => {
    const request = indexedDB.open(database, 1);
    request.onupgradeneeded = () =>
      request.result.createObjectStore('pending', { keyPath: 'scope' });
    request.onerror = () => reject(request.error);
    request.onsuccess = () => resolve(request.result);
  });
}

async function transaction(operation) {
  const db = await openStore();
  try {
    return await new Promise((resolve, reject) => {
      const tx = db.transaction('pending', 'readwrite');
      const request = operation(tx.objectStore('pending'));
      tx.oncomplete = () => resolve(request.result);
      tx.onabort = () => reject(tx.error);
    });
  } finally {
    db.close();
  }
}

export function purgeOfflineReplies() {
  if (typeof indexedDB !== 'undefined') indexedDB.deleteDatabase(database);
}

export function scopeFor(accountId, actorId, device) {
  return JSON.stringify([String(accountId), String(actorId), device.id]);
}

async function cipher(secret) {
  if (!/^[0-9a-f]{64}$/.test(secret)) throw new Error('No device key');
  const bytes = Uint8Array.from(secret.match(/../g), pair =>
    Number.parseInt(pair, 16)
  );
  return crypto.subtle.importKey('raw', bytes, 'AES-GCM', false, [
    'encrypt',
    'decrypt',
  ]);
}

function parameters(scope, key, iv) {
  return {
    name: 'AES-GCM',
    iv,
    additionalData: encoder.encode(JSON.stringify([scope, key])),
  };
}

export async function enqueue(scope, secret, body, signal) {
  const key = crypto.randomUUID();
  const iv = crypto.getRandomValues(new Uint8Array(12));
  const payload = encoder.encode(JSON.stringify(body));
  const encrypted = await crypto.subtle.encrypt(
    parameters(scope, key, iv),
    await cipher(secret),
    payload
  );
  signal.throwIfAborted();
  await transaction(store => store.add({ scope, key, iv, encrypted }));
}

export async function recover(scope, secret) {
  const item = await transaction(store => store.get(scope));
  if (!item) return null;
  const bytes = await crypto.subtle.decrypt(
    parameters(scope, item.key, item.iv),
    await cipher(secret),
    item.encrypted
  );
  return { key: item.key, body: JSON.parse(new TextDecoder().decode(bytes)) };
}

export async function discardReply(scope, key) {
  await transaction(store => {
    const request = store.get(scope);
    request.onsuccess = () => {
      if (request.result?.key === key) store.delete(scope);
    };
    return request;
  });
}
