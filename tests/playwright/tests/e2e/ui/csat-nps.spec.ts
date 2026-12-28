import { test, expect } from '@playwright/test';
import { Login } from '@components/ui';

test('admin sees exactly one scoped survey and a verified visitor can withdraw', async ({ page }) => {
  const email = process.env.TEST_USER_EMAIL;
  const password = process.env.TEST_USER_PASSWORD;
  const ticket = process.env.SURVEY_TEST_CONVERSATION;
  const widget = process.env.SURVEY_TEST_WIDGET;
  const visitor = process.env.SURVEY_TEST_VISITOR;
  if (!email || !password || !ticket || !widget || !visitor) throw new Error('Provide a seeded administrator, ticket and verified visitor');
  const login = new Login(page);
  await login.navigate();
  await login.login(email, password);
  await expect(page).toHaveURL(/\/app\/accounts\/\d+\//);
  const account = new URL(page.url()).pathname.split('/')[3];
  await page.goto(`/app/accounts/${account}/conversations/${ticket}`);
  const open = page.getByText('Resolution survey', {exact:true});
  await expect(page.getByRole('button',{name:'Resolve',exact:true})).toBeVisible();
  if (!(await open.isVisible())) await page.locator('button').filter({has:page.locator('.i-ph-user-bold')}).last().click();
  await open.click({ timeout: 8000 });
  await expect(page.getByText('No survey invitation.')).toBeVisible();
  const url = '/api/v1/widget/survey_invitation';
  const options = { params:{website_token:widget},headers:{'X-Auth-Token':visitor} };
  const invitation = await page.request.get(url,options);
  expect(await invitation.json()).toMatchObject({status:'available',conversation_id:Number(ticket)});
  const send = (accepted:boolean) => page.request.post(url,{
    ...options, headers:{...options.headers,'Idempotency-Key':accepted?'allow':'withdraw'},
    data:{schema_version:1,survey_type:'nps',conversation_id:Number(ticket),accepted},
  });
  expect((await send(true)).status()).toBe(201);
  expect((await send(true)).status()).toBe(200);
  const refresh = page.getByRole('button',{name:'Refresh survey'});
  await refresh.click();
  await expect(page.getByText('NPS · consented · Attempts 0')).toBeVisible();
  expect((await send(false)).status()).toBe(201);
  await refresh.click();
  await expect(page.getByText('NPS · withdrawn · Attempts 0')).toBeVisible();
  await expect(page.getByRole('button',{name:'Retry delivery'})).toHaveCount(0);
});
