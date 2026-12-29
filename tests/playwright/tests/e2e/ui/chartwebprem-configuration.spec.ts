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

test('administrator manages configuration from a dashboard deep link', async ({
  page,
}) => {
  const { email, password } = credentials();
  const login = new Login(page);
  await login.navigate();
  await login.login(email, password);
  await expect(page).toHaveURL(/\/app\/accounts\/\d+\//);
  const account = new URL(page.url()).pathname.split('/')[3];
  const url = `/app/accounts/${account}/chartwebprem/batch-1`;
  await page.goto(url);
  const name = `acceptance-${randomUUID()}`;
  await page.getByLabel(/Configuration name/).fill(name);
  await page.getByLabel(/Settings as a nonempty JSON object/).fill('{"region":"eu"}');
  await page.getByRole('button', { name: 'Create configuration' }).click();
  const entry = page.getByRole('listitem').filter({ hasText: name });
  await expect(entry).toContainText('Version 1');
  await entry.getByRole('button', { name: 'Edit', exact: true }).click();
  await page.getByRole('combobox', { name: 'Status' }).selectOption('degraded');
  await page.getByRole('button', { name: 'Save changes' }).click();
  await expect(entry).toContainText('Version 2');
  await page.reload();
  await expect(entry).toContainText('Degraded');
  await entry.getByRole('button', { name: 'Delete', exact: true }).click();
  await entry.getByRole('button', { name: 'Confirm deletion' }).click();
  await expect(entry).toHaveCount(0);
  await page.reload();
  await expect(page.getByRole('heading', { name: 'Co-Pilot Sidecar' })).toBeVisible();
  await expect(entry).toHaveCount(0);
});
