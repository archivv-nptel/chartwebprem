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

test('vault locks on provider outage and rejects unsealed files before transmission', async ({ page }) => {
  const { email, password } = credentials();
  const login = new Login(page);
  await login.navigate();
  await login.login(email, password);
  await expect(page).toHaveURL(/\/app\/accounts\/\d+\//);
  const account = new URL(page.url()).pathname.split('/')[3];
  await page.goto('/app/accounts/' + account + '/chartwebprem/batch-4');
  await page.getByRole('button', { name: /R21-F18/ }).click();
  await expect(page.getByText(/Vault unavailable/)).toBeVisible();
  const uploads: string[] = [];
  page.on('request', req => {
    if (req.method() === 'POST' && req.url().includes('e2ee-vault')) uploads.push(req.url());
  });
  await page.getByLabel('Signed R08 package').setInputFiles({
    name: 'invalid.json', mimeType: 'application/json',
    buffer: Buffer.from(JSON.stringify({ plaintext: 'example' })),
  });
  await page.getByRole('button', { name: 'Store sealed package' }).click();
  await expect(page.getByText(/Use a valid R08 export/)).toBeVisible();
  expect(uploads).toHaveLength(0);
  await page.getByRole('button', { name: 'Refresh vault' }).click();
  await expect(page.getByText(/Vault unavailable/)).toBeVisible();
});
