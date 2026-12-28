import { test, expect } from '@playwright/test';
import { Login } from '@components/ui';

test('verified CRM context is read-only and refreshes on the conversation', async ({ page }) => {
  const email = process.env.TEST_USER_EMAIL;
  const password = process.env.TEST_USER_PASSWORD;
  const ticket = process.env.CRM_TEST_CONVERSATION;
  const tier = process.env.CRM_TEST_TIER;
  if (!email || !password || !ticket || !tier) throw new Error('Provide a seeded administrator, ticket and verified CRM tier');
  const login = new Login(page);
  await login.navigate();
  await login.login(email, password);
  await expect(page).toHaveURL(/\/app\/accounts\/\d+\//);
  const account = new URL(page.url()).pathname.split('/')[3];
  await page.goto(`/app/accounts/${account}/conversations/${ticket}`);
  const open = page.getByRole('button', { name: 'View CRM account' });
  await expect(page.getByRole("button", { name: "Resolve", exact: true })).toBeVisible();
  if (!(await open.isVisible())) await page.locator('button').filter({ has: page.locator('.i-ph-user-bold') }).last().click({timeout:8000});
  await open.click({timeout: 8000});
  const result = page.getByRole('status').filter({hasText:tier});
  await expect(result).toBeVisible();
  await expect(result.locator('input, textarea, select')).toHaveCount(0);
  await page.getByRole('button', { name: 'Refresh CRM account' }).click();
  await expect(result).toBeVisible();
});
