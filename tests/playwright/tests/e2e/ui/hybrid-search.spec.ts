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

test('scoped lexical fallback returns live article links', async ({
  page,
}) => {
  const { email, password } = credentials();
  const login = new Login(page);
  await login.navigate();
  await login.login(email, password);
  await expect(page).toHaveURL(/\/app\/accounts\/\d+\//);
  const account = new URL(page.url()).pathname.split('/')[3];
  await page.goto(`/app/accounts/${account}/chartwebprem/batch-3`);
  await page.getByRole('button', {name:/R21-F14/}).click();
  const id = process.env.TEST_PORTAL_ID;
  if (!id) throw new Error('Set TEST_PORTAL_ID for the isolated returns help center');
  await page.getByLabel('Portal ID').fill(id);
  await page.getByRole('button',{name:'Capture articles'}).click();
  await page.getByLabel('Article query').fill('Refund');
  await page.getByRole('button',{name:'Search page'}).click();
  const link = page.getByRole('link',{name:'Return shipping'});
  await expect(link).toHaveAttribute('href', /^\/hc\/returns\/articles\//);
  await expect(page.getByText(/Local keyword results/)).toBeVisible();
  await page.getByRole('button',{name:'Refresh articles'}).click();
  await expect(link).toHaveCount(0);
  await page.getByRole('button',{name:'Remove checkpoint'}).click();
  await expect(page.getByText('No article checkpoints yet.')).toBeVisible();
});
