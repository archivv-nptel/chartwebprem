import { randomUUID } from 'node:crypto';
import { test, expect } from '@playwright/test';
import { Login } from '@components/ui';

test('an administrator processes a checksummed message and deletes its local record', async ({ page }) => {
  const email = process.env.TEST_USER_EMAIL;
  const password = process.env.TEST_USER_PASSWORD;
  if (!email || !password) throw new Error('Provide an isolated administrator account');
  const login = new Login(page);
  await login.navigate();
  await login.login(email, password);
  await expect(page).toHaveURL(/\/app\/accounts\/\d+\//);
  const account = new URL(page.url()).pathname.split('/')[3];
  await page.goto(`/app/accounts/${account}/chartwebprem/batch-1`);
  await page.getByRole('button', { name: 'Omnichannel Inbox' }).click();
  const body = 'WhatsApp ' + randomUUID();
  await page.getByRole('combobox', { name: 'Channel', exact: true }).selectOption('whatsapp');
  await page.getByLabel('Content', { exact: true }).fill(body);
  await page.getByRole('button', { name: 'Add record' }).click();
  const row = page.getByRole('listitem').filter({ hasText: body });
  await expect(row).toContainText('whatsapp');
  await row.getByRole('button', { name: 'Edit', exact: true }).click();
  await page.getByLabel('Content', { exact: true }).fill(body + ' updated');
  await page.getByRole('button', { name: 'Save changes', exact: true }).click();
  await expect(row).toContainText('updated');
  await row.getByRole('button', { name: 'Delete' }).click();
  await row.getByRole('button', { name: 'Confirm deletion' }).click();
  await expect(row).toHaveCount(0);
});
