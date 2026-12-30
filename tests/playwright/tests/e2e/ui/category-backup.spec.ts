import { test, expect } from '@playwright/test';
import { Login } from '@components/ui';

test('restore a category backup and independently verify the reloaded archive', async ({ page }) => {
  const email = process.env.TEST_USER_EMAIL;
  const password = process.env.TEST_USER_PASSWORD;
  if (!email || !password) throw new Error('Set isolated administrator credentials');
  const login = new Login(page);
  await login.navigate();
  await login.login(email, password);
  await expect(page).toHaveURL(/\/app\/accounts\/\d+\//);
  const account = new URL(page.url()).pathname.split('/')[3];
  await page.goto('/app/accounts/' + account + '/chartwebprem/batch-4');
  const feature = page.getByRole('button', {name:/R21-F17/});
  await feature.click();
  await expect(page.getByText('No backups yet.')).toBeVisible();
  await page.getByLabel('Retention in days').fill('7');
  const responses: number[] = [];
  await page.route(/\/storage-partitions\/snapshots\?/, async route => {
    if (route.request().method() !== 'POST') {
      await route.continue();
      return;
    }
    const [first, retry] = await Promise.all([route.fetch(), route.fetch()]);
    responses.push(first.status(), retry.status());
    await route.fulfill({ response: first });
    await first.dispose();
    await retry.dispose();
  });
  await page.getByRole('button', { name: 'Back up categories' }).click();
  await expect(page.getByText(/Version 1/)).toBeVisible();
  expect(responses.sort()).toEqual([200, 201]);
  await expect(page.getByRole('button', {name:'Delete expired backup'})).toBeDisabled();
  await page.getByRole('button', {name:'Restore archive'}).click();
  await expect(page.getByText(/Version 2/)).toBeVisible();
  await page.reload();
  await feature.click();
  await page.getByRole('button', {name:'Verify archive'}).click();
  await expect(page.getByText('Archive checksum matches')).toBeVisible();
  await expect(page.getByRole('button', {name:'Verify archive'})).toHaveCount(1);
});
