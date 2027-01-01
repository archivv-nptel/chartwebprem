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

test('preview, checkpoint, import and roll back sample contacts', async ({page}) => {
  const { email, password } = credentials();
  const login = new Login(page);
  await login.navigate();
  await login.login(email, password);
  await expect(page).toHaveURL(/\/app\/accounts\/\d+\//);
  const account = new URL(page.url()).pathname.split('/')[3];
  await page.goto(`/app/accounts/${account}/chartwebprem/batch-4`);
  const panel=page.getByRole('button',{name:/R21-F19/});
  await panel.click();
  const demo=page.getByLabel('Try two reversible sample contacts');
  await demo.uncheck();
  await page.getByLabel('Source template').selectOption('ecommerce_helpdesk');
  await page.getByLabel('Contact file').setInputFiles({
    name:'input.csv',mimeType:'text/csv',
    buffer:Buffer.from('buyer_email,buyer_name,customer_id\nuser@example.org,Max,123\nuser@example.org,Max,123'),
  });
  await page.getByRole('button',{name:'Preview import'}).click();
  await expect(page.getByText('Row 2 is duplicate')).toBeVisible();
  const save=page.getByRole('button',{name:'Save checkpoint'});
  await expect(save).toBeDisabled();
  await demo.check();
  await page.getByRole('button',{name:'Preview import'}).click();
  await expect(page.getByText('2 valid rows, 0 errors')).toBeVisible();
  await save.click();
  await expect(page.getByText('Imported 0 of 2 contacts')).toBeVisible();
  const link = page.getByRole('link', { name: 'Open the dedicated import page' });
  await expect(link).toHaveAttribute('href', '/app/accounts/' + account + '/chartwebprem/contact-imports');
  // A fresh browser context retains the login but has an empty HTTP cache.
  const cold = await page.context().browser()!.newContext({
    storageState: await page.context().storageState(),
  });
  try {
    const freshPage = await cold.newPage();
    await freshPage.goto(new URL((await link.getAttribute('href'))!, page.url()).href);
    await expect(freshPage.getByText('Imported 0 of 2 contacts')).toBeVisible();
    await freshPage.getByRole('button', { name: 'Refresh imports' }).click();
    await measurePaint(freshPage, 'cold');
  } finally {
    await cold.close();
  }
  await link.click();
  await expect(page).toHaveURL(/contact-imports$/);
  await expect(page.getByText('Imported 0 of 2 contacts')).toBeVisible();
  await page.reload();
  const row=page.getByRole('article').filter({hasText:'ecommerce_helpdesk'});
  await row.getByRole('button',{name:'Start or resume import'}).click();
  await expect(row.getByText('Imported 2 of 2 contacts')).toBeVisible();
  await row.getByRole('button',{name:'Remove samples and checkpoint'}).click();
  await expect(row).toHaveCount(0);
  await measurePaint(page, 'reload');
});

async function measurePaint(page: import('@playwright/test').Page, sample: string) {
  const lcp=await page.evaluate(async()=>new Promise<number>(resolve=>{
    new PerformanceObserver(list=>resolve(list.getEntries().at(-1)?.startTime || 0)).observe({type:'largest-contentful-paint',buffered:true});
  }));
  expect(lcp).toBeGreaterThan(0);
  console.log('Contact imports LCP in ms', sample, lcp);
  expect(lcp).toBeLessThan(1200);
}
