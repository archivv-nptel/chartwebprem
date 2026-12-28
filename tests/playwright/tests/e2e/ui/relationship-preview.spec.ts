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

test('local relationship preview changes only simulated permissions', async ({
  page,
}) => {
  const { email, password } = credentials();
  const login = new Login(page);
  await login.navigate();
  await login.login(email, password);
  await expect(page).toHaveURL(/\/app\/accounts\/\d+\//);
  const account = new URL(page.url()).pathname.split('/')[3];
  await page.goto(`/app/accounts/${account}/chartwebprem/batch-2`);
  await page.getByRole('button', {name:/R21-F09/}).click();
  const user = 'user:'+randomUUID();
  await page.getByLabel('Subject',{exact:true}).fill(user);
  await page.getByLabel('Relation',{exact:true}).fill('read');
  await page.getByLabel('Object type',{exact:true}).fill('conversation');
  await page.getByLabel('Object ID',{exact:true}).fill('7');
  const check = page.getByRole('button',{name:'Test relationship'});
  await check.click();
  await expect(page.getByText('No matching relationship')).toBeVisible();
  await page.getByRole('button',{name:'Save preview'}).click();
  await expect(page.getByText(user,{exact:false})).toBeVisible();
  await check.click();
  await expect(page.getByText('Preview matched')).toBeVisible();
  await page.getByRole('button',{name:'Remove preview'}).click();
  await expect(page.getByText(user,{exact:false})).toHaveCount(0);
  await check.click();
  await expect(page.getByText('No matching relationship')).toBeVisible();
});
