import { randomUUID } from 'node:crypto';
import { test, expect } from '@playwright/test';
import { Login } from '@components/ui';

test('an administrator evaluates a policy and retires it', async ({ page }) => {
  const email = process.env.TEST_USER_EMAIL;
  const password = process.env.TEST_USER_PASSWORD;
  if (!email || !password) throw new Error('Provide an isolated administrator account');
  const login = new Login(page);
  await login.navigate();
  await login.login(email, password);
  await expect(page).toHaveURL(/\/app\/accounts\/\d+\//);
  const account = new URL(page.url()).pathname.split('/')[3];
  await page.goto(`/app/accounts/${account}/chartwebprem/batch-1`);
  await page.getByRole('button', { name: 'SLA Routing' }).click();
  const name = 'SLA-' + randomUUID();
  await page.getByLabel('Policy name').fill(name);
  await page.getByRole('button', { name: 'Add record' }).click();
  const row = page.getByRole('listitem').filter({ hasText: name });
  await expect(row).toBeVisible();
  await page.getByLabel('Escalation policy').selectOption({ label: name });
  await page.getByLabel('Ticket opened at local time').fill('2025-01-01T10:00');
  await page.getByLabel('Customer request').fill('Production outage');
  await page.getByRole('button', { name: 'Evaluate and notify subscribers' }).click();
  await expect(page.getByRole('status').filter({ hasText: 'breached' })).toBeVisible();
  await row.getByRole('button', { name: 'Delete' }).click();
  await row.getByRole('button', { name: 'Confirm deletion' }).click();
  await expect(row).toHaveCount(0);
});
