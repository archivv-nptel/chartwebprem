import { randomUUID } from 'node:crypto';
import { test, expect } from '@playwright/test';
import { Login } from '@components/ui';

test('an administrator previews a grounded answer and deletes the replica', async ({ page }) => {
  const email = process.env.TEST_USER_EMAIL;
  const password = process.env.TEST_USER_PASSWORD;
  if (!email || !password) throw new Error('Provide an isolated administrator account');
  const login = new Login(page);
  await login.navigate();
  await login.login(email, password);
  await expect(page).toHaveURL(/\/app\/accounts\/\d+\//);
  const account = new URL(page.url()).pathname.split('/')[3];
  await page.goto(`/app/accounts/${account}/chartwebprem/batch-1`);
  await page.getByRole('button', { name: 'KB Deflection' }).click();
  const name = 'Reset password ' + randomUUID();
  await page.getByLabel('Article title').fill(name);
  await page.getByLabel('Content', { exact: true }).fill('Reset your password in Settings.');
  await page.getByRole('button', { name: 'Add record' }).click();
  const row = page.getByRole('listitem').filter({ hasText: name });
  await expect(row).toBeVisible();
  await page.getByLabel('Customer request').fill('Reset password');
  await page.getByRole('button', { name: 'Preview citations from this account' }).click();
  await expect(page.getByRole('status').filter({ hasText: 'Reset your password in Settings.' })).toBeVisible();
  await row.getByRole('button', { name: 'Delete' }).click();
  await row.getByRole('button', { name: 'Confirm deletion' }).click();
  await expect(row).toHaveCount(0);
});
