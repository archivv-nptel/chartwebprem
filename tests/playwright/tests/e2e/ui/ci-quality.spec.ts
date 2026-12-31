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

test('the contract panel reports nested drift and saves the published baseline', async ({
  page,
}) => {
  const { email, password } = credentials();
  const login = new Login(page);
  await login.navigate();
  await login.login(email, password);
  await expect(page).toHaveURL(/\/app\/accounts\/\d+\//);
  const account = new URL(page.url()).pathname.split('/')[3];
  await page.goto(`/app/accounts/${account}/chartwebprem/batch-3`);
  await page.getByRole('button', {name:/R21-F15/}).click();
  const schema = page.getByLabel('Proposed request schema');
  const save = page.getByRole('button',{name:'Check and save'});
  await expect(save).toBeEnabled();
  const candidate = JSON.parse(await schema.inputValue());
  delete candidate.properties.fields.properties.status;
  await schema.fill(JSON.stringify(candidate));
  await save.click();
  await expect(page.getByText('Incompatible',{exact:true})).toBeVisible();
  await expect(page.getByText('$.fields.status',{exact:true})).toBeVisible();
  await page.getByRole('button',{name:'Remove check'}).click();
  await expect(page.getByText('No saved checks yet.')).toBeVisible();
  await page.getByRole('button',{name:'Restore published schema'}).click();
  await save.click();
  await expect(page.getByText('Compatible',{exact:true})).toBeVisible();
  await page.reload();
  await page.getByRole('button',{ name:/R21-F15/ }).click();
  await expect(page.getByText('Compatible',{exact:true})).toHaveCount(1);
});
