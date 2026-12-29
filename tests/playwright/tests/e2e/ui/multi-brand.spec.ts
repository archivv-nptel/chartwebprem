import { randomUUID } from 'node:crypto';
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

test('verified portal publishes and withdraws a scoped theme', async ({
  page,
}) => {
  const { email, password } = credentials();
  const login = new Login(page);
  await login.navigate();
  await login.login(email, password);
  await expect(page).toHaveURL(/\/app\/accounts\/\d+\//);
  const account = new URL(page.url()).pathname.split('/')[3];
  await page.goto(`/app/accounts/${account}/chartwebprem/batch-2`);
  await page.getByRole('button', {name:/R21-F08/}).click();
  const host = process.env.TEST_PORTAL_HOST;
  const id = process.env.TEST_PORTAL_ID;
  if (!host || !id) throw new Error('Set TEST_PORTAL_HOST and TEST_PORTAL_ID for an isolated support portal');
  const name = 'Brand ' + randomUUID();
  await page.getByLabel('Verified host').fill(host);
  await page.getByLabel('Portal ID').fill(id);
  await page.getByLabel('Brand name').fill(name);
  for (const step of ['Save draft', 'Initialize', 'Mount theme', 'Publish brand']) {
    await page.getByRole('button',{ name: step, exact: true }).click();
  }
  await expect(page.getByRole('button',{name:'Publish brand'})).toHaveCount(0);
  const visitor = await page.context().browser()!.newPage();
  try {
    const portalUrl = new URL('/hc/support/en', page.url());
    portalUrl.hostname = host;
    const response = await visitor.goto(portalUrl.href);
    expect(response?.headers()['cache-control']).toContain('no-store');
    await expect(visitor).toHaveTitle(name);
    await expect(visitor.locator('html')).toHaveAttribute('data-brand-mode', 'wasm');
    await page.getByRole('button',{name:'Withdraw brand'}).click();
    await expect(page.getByRole('button',{name:'Initialize',exact:true})).toBeVisible();
    await visitor.reload();
    await expect(visitor).toHaveTitle('Unbranded help');
    await page.getByRole('button',{ name:'Delete brand'}).click();
    await expect(page.getByText(name)).toHaveCount(0);
  } finally {
    await visitor.close();
  }
});
