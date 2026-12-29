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

test('operator reviews a failed R07 receipt and requeues it once', async ({
  page,
}) => {
  const { email, password } = credentials();
  const login = new Login(page);
  await login.navigate();
  await login.login(email, password);
  await expect(page).toHaveURL(/\/app\/accounts\/\d+\//);
  const account = new URL(page.url()).pathname.split('/')[3];
  await page.goto(`/app/accounts/${account}/chartwebprem/batch-3`);
  await expect(page.getByText('R07 export is enabled')).toBeVisible();
  const button=page.getByRole('button',{name:'Retry failed deliveries'});
  await expect(button).toBeVisible();
  await button.click();
  await expect(page.getByText('Requeued 1 deliveries.')).toBeVisible();
  await expect(button).toHaveCount(0);
  await page.getByRole('button',{name:'Refresh delivery'}).click();
  await expect(page.getByText(/Pending 1 .*Failed 0/)).toBeVisible();
});
