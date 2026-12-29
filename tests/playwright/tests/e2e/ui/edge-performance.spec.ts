import { test, expect } from '@playwright/test';
import { Login } from '@components/ui';

test('measures a published article and replays a concurrent benchmark once', async ({ page }) => {
  const email = process.env.TEST_USER_EMAIL;
  const password = process.env.TEST_USER_PASSWORD;
  if (!email || !password) throw new Error('Provide an administrator with one published test article');
  const login = new Login(page);
  await login.navigate();
  await login.login(email, password);
  await expect(page).toHaveURL(/\/app\/accounts\/\d+\//);
  const account = new URL(page.url()).pathname.split('/')[3];
  await page.goto('/app/accounts/' + account + '/chartwebprem/batch-5');
  const feature = page.getByRole('button', { name: /R21-F21/ });
  await feature.click();
  await expect(page.getByText('No measurements yet.')).toBeVisible();
  const statuses: number[] = [];
  await page.route('**/edge-perf/benchmarks?*', async route => {
    if (route.request().method() !== 'POST') return route.continue();
    const pair = await Promise.all([route.fetch(), route.fetch()]);
    statuses.push(...pair.map(item => item.status()));
    await route.fulfill({ response: pair[0] });
  });
  await page.getByRole('button', { name: 'Measure rendering' }).click();
  await expect(page.getByText(/μs uncached/)).toHaveCount(1);
  expect(statuses.sort()).toEqual([200, 201]);
  await page.reload();
  await feature.click();
  await expect(page.getByText(/μs uncached/)).toHaveCount(1);
  await expect(page.getByText(/Reached the 40% target|Below the 40% target/)).toBeVisible();
});
