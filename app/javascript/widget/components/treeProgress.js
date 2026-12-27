// Keep the draft in this widget instance only. Never use URLs or browser
// storage to carry answer text into the conversation.
let pending;
export function prepareDraft(token, text) {
  pending = text ? { token, text, expiry: Date.now() + 120000 } : undefined;
}
export function takeDraft(token) {
  const draft = pending;
  pending = undefined;
  return draft && draft.token === token && Date.now() < draft.expiry
    ? draft.text
    : '';
}

const itemKey = token => 'cw.troubleshoot.' + token;
export function rememberPath(token, version, path) {
  if (!path) {
    sessionStorage.removeItem(itemKey(token));
    return;
  }
  const expiry = Date.now() + 30 * 60 * 1000;
  sessionStorage.setItem(
    itemKey(token),
    JSON.stringify({ expiry, version, path })
  );
}

export function resumePath(token, graph) {
  const raw = sessionStorage.getItem(itemKey(token));
  if (!raw) return null;
  const { version, path, expiry } = JSON.parse(raw);
  const valid =
    version === graph.version &&
    Number.isSafeInteger(version) &&
    Number.isSafeInteger(expiry) &&
    expiry > Date.now() &&
    Array.isArray(path) &&
    path.length <= 64 &&
    path[0] === graph.start &&
    path.every(
      (id, i) =>
        Object.hasOwn(graph.steps, id) &&
        (i === 0 ||
          Object.values(graph.steps[path[i - 1]].choices ?? {}).includes(id))
    );
  if (valid) return path;
  rememberPath(token, version, null);
  return null;
}
