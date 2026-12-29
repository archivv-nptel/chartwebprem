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

test('a mutating tool waits for a different administrator', async ({
  page,
}) => {
  const { email, password } = credentials();
  const login = new Login(page);
  await login.navigate();
  await login.login(email, password);
  await expect(page).toHaveURL(/\/app\/accounts\/\d+\//);
  const account = new URL(page.url()).pathname.split('/')[3];
  await page.goto(`/app/accounts/${account}/chartwebprem/batch-3`);
  await page.getByRole('button', {name:/R21-F12/}).click();
  const token = process.env.TEST_MCP_CAPABILITY;
  if (!token) throw new Error('Set TEST_MCP_CAPABILITY for the isolated flag tool');
  await page.getByLabel('Registered tool').selectOption('flag');
  await page.getByLabel('Arguments (JSON object)').fill('{"ok":true}');
  const credential = page.getByLabel('Short-lived R22 capability');
  await credential.fill(token);
  await page.getByRole('button',{name:'Submit tool call'}).click();
  await expect(page.getByText('pending_approval',{exact:true})).toBeVisible();
  await expect(credential).toHaveValue('');
  await expect(page.getByRole('button',{name:'Approve call'})).toBeDisabled();
  await page.getByRole('button',{name:'Refresh tool calls'}).click();
  await expect(page.getByText('pending_approval',{exact:true})).toBeVisible();
});
