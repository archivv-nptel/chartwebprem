import { test, expect } from '@playwright/test';
import { Login } from '@components/ui';

test('host requests scoped consent and observes a refusal without opening a call', async ({ page }) => {
  const email = process.env.TEST_USER_EMAIL;
  const password = process.env.TEST_USER_PASSWORD;
  const ticket = process.env.VOICE_TEST_CONVERSATION;
  const widget = process.env.VOICE_TEST_WIDGET;
  const visitor = process.env.VOICE_TEST_VISITOR;
  if (!email || !password || !ticket || !widget || !visitor) throw new Error('Provide a seeded administrator, ticket and verified visitor');
  const login = new Login(page);
  await login.navigate();
  await login.login(email, password);
  await expect(page).toHaveURL(/\/app\/accounts\/\d+\//);
  const account = new URL(page.url()).pathname.split('/')[3];
  await page.goto(`/app/accounts/${account}/conversations/${ticket}`);
  const open = page.getByText('Live support', {exact:true});
  await expect(page.getByRole('button',{name:'Resolve',exact:true})).toBeVisible();
  if (!(await open.isVisible())) await page.locator('button').filter({has:page.locator('.i-ph-user-bold')}).last().click();
  await open.click({ timeout: 8000 });
  await page.getByLabel('Session type').selectOption('voice_and_screen');
  await page.getByRole('button',{name:'Request consent'}).click();
  await expect(page.getByText('Waiting for consent')).toBeVisible();
  const url = '/api/v1/widget/voice_sessions';
  const options = { params:{website_token:widget},headers:{'X-Auth-Token':visitor} };
  const invitation = await page.request.get(url,options);
  expect(invitation.ok()).toBeTruthy();
  const { id,mode,version } = await invitation.json();
  expect(mode).toBe('voice_and_screen');
  const result = await page.request.post(url+'/'+id+'/respond_to_invitation',{
    ...options,data:{schema_version:1,mode,expected_version:version,event:'decline'},
  });
  expect(result.ok()).toBeTruthy();
  await page.getByRole('button',{name:'Refresh status'}).click();
  await expect(page.getByText('No active invitation.')).toBeVisible();
  await expect(page.getByRole('button',{name:'Open secure call'})).toHaveCount(0);
});
