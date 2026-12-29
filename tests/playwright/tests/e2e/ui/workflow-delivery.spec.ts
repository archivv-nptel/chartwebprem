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

test('assignment policy snapshots survive dashboard reload', async ({
  page,
}) => {
  const { email, password } = credentials();
  const login = new Login(page);
  await login.navigate();
  await login.login(email, password);
  await expect(page).toHaveURL(/\/app\/accounts\/\d+\//);
  const account = new URL(page.url()).pathname.split('/')[3];
  await page.goto(`/app/accounts/${account}/chartwebprem/batch-3`);
  await page.getByRole('button', {name:/R21-F13/}).click();
  const id = process.env.TEST_POLICY_ID;
  if (!id) throw new Error('Set TEST_POLICY_ID to an assignment policy in the isolated account');
  await page.getByLabel('Assignment policy ID').fill(id);
  await page.getByRole('button', {name:'Queue policy snapshot'}).click();
  const subject = page.getByText('assignment_policies/'+id,{exact:true}).first();
  await expect(subject).toBeVisible();
  await page.getByRole('button', {name:'Refresh deliveries'}).click();
  await expect(subject).toBeVisible();
  await page.reload();
  await page.getByRole('button', {name:/R21-F13/}).click();
  await expect(subject).toBeVisible();
});
