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

test('administrator blocks a protected R38 prompt before transmission', async ({
  page,
}) => {
  const { email, password } = credentials();
  const login = new Login(page);
  await login.navigate();
  await login.login(email, password);
  await expect(page).toHaveURL(/\/app\/accounts\/\d+\//);
  const account = new URL(page.url()).pathname.split('/')[3];
  await page.goto(`/app/accounts/${account}/chartwebprem/batch-2`);
  await page.getByRole('button', { name: /R21-F10/ }).click();
  const name = `routing-${randomUUID()}`;
  await page.getByLabel('Policy name', {exact:true}).fill(name);
  await page.getByRole('checkbox', {name:/fast/}).check();
  await page.getByRole('button', {name:'Create routing policy'}).click();
  await expect(page.getByText(name+' · Version 1')).toBeVisible();
  await page.getByLabel('Test prompt').fill('Test agent@example.test');
  await page.getByRole('button',{name:'Send test to R38'}).click();
  await expect(page.getByRole('alert')).toContainText('was rejected');
  await page.getByRole('button',{name:'Delete policy'}).click();
  await page.getByRole('button',{name:'Confirm policy deletion'}).click();
  await expect(page.getByText(name+' · Version 1')).toHaveCount(0);
});
