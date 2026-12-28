import { test } from 'node:test';
import assert from 'node:assert/strict';
import { createServer } from 'node:http';
import { spawn } from 'node:child_process';
import { once } from 'node:events';
import { fileURLToPath } from 'node:url';

const script = fileURLToPath(new URL('./check-review-app.sh', import.meta.url));
const healthy = {
  version: '4.20.1',
  timestamp: '2026-12-27 02:30:00',
  queue_services: 'ok',
  data_services: 'ok',
};

async function check(t, replies) {
  let calls = 0;
  const server = createServer((_, res) => {
    const [code, payload] = replies[calls++] ?? [500, {}];
    res.writeHead(code);
    res.end(typeof payload === 'string' ? payload : JSON.stringify(payload));
  });
  server.listen(0, '127.0.0.1');
  await once(server, 'listening');
  t.after(() => server.close());
  const url = 'http://127.0.0.1:' + server.address().port + '/api';
  const child = spawn('bash', [script, url, String(replies.length), '0']);
  const [status] = await once(child, 'exit');
  return { status, calls };
}

test('requires a healthy service snapshot on the same response as HTTP 200', async t => {
  const result = await check(t, [[503, healthy], [200, '<html>Maintenance</html>']]);
  assert.deepEqual(result, { status: 1, calls: 2 });
});

test('bounds retries and rejects unhealthy dependencies and malformed metadata', async t => {
  const replies = [
    [200, { ...healthy, queue_services: 'failing' }],
    [200, { ...healthy, data_services: 'failing' }],
    [200, { ...healthy, version: '' }],
    [200, { ...healthy, timestamp: null }],
    [200, JSON.stringify(healthy) + '\n{}'],
    [404, healthy],
  ];
  assert.deepEqual(await check(t, replies), { status: 1, calls: replies.length });
});

test('finishes on the first healthy response after startup', async t => {
  const replies = [[503, {}], [200, healthy], [500, {}]];
  assert.deepEqual(await check(t, replies), { status: 0, calls: 2 });
});
