import { test, expect } from '@playwright/test';
import { Login } from '@components/ui';

function credentials() {
  const email = process.env.TEST_USER_EMAIL;
  const password = process.env.TEST_USER_PASSWORD;
  if (!email || !password) {
    throw new Error('Set TEST_USER_EMAIL and TEST_USER_PASSWORD for an isolated administrator account');
  }
  return { email, password };
}

test('an SDK token is displayed once and stops working after revocation', async ({page}) => {
  const { email, password } = credentials();
  const login = new Login(page);
  await login.navigate();
  await login.login(email, password);
  await expect(page).toHaveURL(/\/app\/accounts\/\d+\//);
  const account = new URL(page.url()).pathname.split('/')[3];
  await page.goto(`/app/accounts/${account}/chartwebprem/batch-4`);
  const panel = page.getByRole('button', {name:/R21-F16/});
  await panel.click();
  const name = 'Reports-' + Date.now();
  await page.getByLabel('Grant name').fill(name);
  await page.getByLabel('read:analytics').check();
  await page.getByRole('button',{name:'Issue grant'}).click();
  const secret = page.getByLabel('One-time access token');
  await expect(secret).toBeVisible();
  let key = await secret.inputValue();
  const read = () => page.request.post('/api/v2/chartwebprem/sdk/v1/list_campaigns', {
    headers: { Authorization: 'Bearer ' + key },
    data: {account_id: Number(account), after_id: 0, limit: 10},
  });
  expect((await read()).status()).toBe(200);
  await page.reload();
  await panel.click();
  const row = page.getByRole('article').filter({hasText:name});
  await expect(row).toHaveCount(1);
  await expect(secret).toHaveCount(0);
  await row.getByRole('button',{name:/Rotate token/}).click();
  await expect(secret).toBeVisible();
  expect((await read()).status()).toBe(401);
  key = await secret.inputValue();
  expect((await read()).status()).toBe(200);
  await row.getByRole('button',{name:'Revoke grant'}).click();
  await expect(row).toHaveCount(0);
  expect((await read()).status()).toBe(401);
});
