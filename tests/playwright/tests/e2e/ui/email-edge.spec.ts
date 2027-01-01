import { createHmac, randomUUID } from 'node:crypto';
import { test, expect } from '@playwright/test';
import { Login } from '@components/ui';

test.use({ trace: 'off', video: 'off', screenshot: 'off' });

function required(name: string) {
  const value = process.env[name];
  if (!value) throw new Error('Provide a dedicated test account and ' + name);
  return value;
}

test('concurrent R25 mailbox and webhook retries append one visible reply', async ({ page }) => {
  const credential = required('TEST_R25_SECRET');
  const number = required('TEST_R25_CONVERSATION');
  const sender = required('TEST_R25_CONTACT');
  const sign = (fields: unknown[]) =>
    createHmac('sha256', credential).update(JSON.stringify(fields)).digest('hex');
  const login = new Login(page);
  await login.navigate();
  await login.login(required('TEST_USER_EMAIL'), required('TEST_USER_PASSWORD'));
  await expect(page).toHaveURL(/\/app\/accounts\/\d+\//);
  const account = Number(new URL(page.url()).pathname.split('/')[3]);
  const base = '/app/accounts/' + account;
  await page.goto(base + '/chartwebprem/batch-6');
  const feature = page.getByRole('button', { name: /R21-F26/ });
  await feature.click();
  await expect(page.getByText('No email deliveries yet.')).toBeVisible();
  await page.getByLabel('Conversation number').fill(number);
  await page.getByLabel('Message to the conversation contact').fill('Confirm your booking');
  const sent = page.waitForResponse(r =>
    r.request().method() === 'POST' && r.url().includes('/email-edge/deliveries?')
  );
  await page.getByRole('button', { name: 'Queue email' }).click();
  const response = await sent;
  expect(response.status()).toBe(201);
  const { id } = await response.json();
  const delivery = page.getByRole('article').filter({ hasText: 'Delivered' });
  await expect(delivery).toHaveCount(1);
  const text = 'Booking confirmed ' + randomUUID();
  const data = JSON.stringify({
    schema_version: 1,
    contract: 'contracts.download.rpc.v1',
    tenant_id: account,
    delivery_id: id,
    receipt_id: 'r25-test-' + id,
    reply_token: sign(['reply', account, id]),
    message_id: randomUUID() + '@example.test',
    sender_email: sender,
    message_text: text,
    auto_submitted: 'no',
  });
  const stamp = String(Math.floor(Date.now() / 1000));
  const receipts = await Promise.all(['mailbox', 'webhook'].map(async channel => {
    const result = await page.request.post('/api/v2/chartwebprem/email-edge/replies/' + channel, {
      headers: {
        'Content-Type': 'application/json',
        'X-R25-Timestamp': stamp,
        'X-R25-Signature': sign([channel, stamp, data]),
      },
      data,
    });
    expect(result.status()).toBe(200);
    return result.json();
  }));
  expect(receipts[0].message_id).toBe(receipts[1].message_id);
  expect(receipts.map(r => r.replayed).sort()).toEqual([false, true]);
  await page.reload();
  await feature.click();
  await expect(delivery.getByText('Replies received · 1')).toBeVisible();
  await page.goto(base + '/conversations/' + number);
  await expect(page.getByText(text, { exact: true })).toBeVisible();
});
