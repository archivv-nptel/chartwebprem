import { test, expect } from '@playwright/test';
import { createHmac } from 'node:crypto';
import { Login } from '@components/ui';

test('billing counts one accepted event across retries and persists after reload', async ({ page, request }) => {
  const email = process.env.TEST_USER_EMAIL;
  const password = process.env.TEST_USER_PASSWORD;
  const secret = process.env.CHARTWEBPREM_R07_METER_SECRET;
  if (!email || !password || !secret) throw new Error('Provide an isolated administrator and metering fixture');
  const login = new Login(page);
  await login.navigate();
  await login.login(email, password);
  await expect(page).toHaveURL(/\/app\/accounts\/\d+\//);
  const account = new URL(page.url()).pathname.split('/')[3];
  await page.goto('/app/accounts/' + account + '/chartwebprem/batch-4');
  const feature = page.getByRole('button', {name:/R21-F20/});
  await feature.click();
  await expect(page.getByText('No accepted usage in this period.')).toBeVisible();
  const now = Math.floor(Date.now()/1000);
  const data = JSON.stringify({contract:'contracts.telemetry.otel.v1',meter:'accepted_operation',
    tenant_id:Number(account),event_id:'ui-concurrent',units:7,occurred_at:now,customer:'cus_Browser'});
  const headers = {'Content-Type':'application/json', 'X-R07-Timestamp':String(now),
    'X-R07-Signature':createHmac('sha256',secret).update(now+'.'+data).digest('hex')};
  const send = () => request.post('/api/v2/chartwebprem/billing-entitlements/billing/telemetry',{headers,data});
  const results = await Promise.all([send(),send()]);
  expect(results.map(item=>item.status()).sort()).toEqual([200,201]);
  await page.getByRole('button',{name:'Refresh billing'}).click();
  await expect(page.getByText('7 of 50000 units used')).toBeVisible();
  await page.reload();
  await feature.click();
  await expect(page.getByText('7 of 50000 units used')).toBeVisible();
  await expect(page.getByText('Self-service billing is unavailable for this account.')).toBeVisible();
});
