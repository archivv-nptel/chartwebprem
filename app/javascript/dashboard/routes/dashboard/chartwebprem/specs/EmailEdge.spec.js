import { flushPromises, mount } from '@vue/test-utils';
import { configurationRequest } from '../configuration';
import EmailEdge from '../operations/R21-F26.vue';

vi.mock('../configuration', () => ({ configurationRequest: vi.fn() }));

const row = {
  id: 'letter',
  conversation_id: 42,
  version: 2,
  sender_domain: 'mail.example.test',
  status: 'deferred',
  created_at: '2026-12-30T00:00:00Z',
};
describe('Email deliveries', () => {
  let wrapper;
  async function open(items = []) {
    configurationRequest.mockResolvedValueOnce({ items });
    wrapper = mount(EmailEdge, { props: { accountId: 7 } });
    await flushPromises();
  }
  beforeEach(() => {
    vi.stubGlobal('crypto', { randomUUID: vi.fn(() => 'key') });
  });
  afterEach(() => {
    wrapper.unmount();
    configurationRequest.mockReset();
    vi.unstubAllGlobals();
  });

  it('reuses the request after a lost response and displays one delivery', async () => {
    await open();
    expect(wrapper.text()).toContain('EMAIL_EDGE.EMPTY');
    await wrapper.get('input').setValue('42');
    await wrapper.get('textarea').setValue('Hello');
    configurationRequest.mockRejectedValueOnce({ status: 503 });
    await wrapper.get('form').trigger('submit');
    await flushPromises();
    expect(wrapper.get('[role="alert"]').text()).toContain('UNAVAILABLE');
    configurationRequest
      .mockResolvedValueOnce({ ...row, replayed: true })
      .mockResolvedValueOnce({ items: [row] });
    await wrapper.get('form').trigger('submit');
    await flushPromises();
    expect(crypto.randomUUID).toHaveBeenCalledTimes(1);
    expect(configurationRequest.mock.calls[2][0]).toMatchObject({
      key: 'key',
      accountId: 7,
      method: 'POST',
      body: { schema_version: 1, conversation_id: 42, message_text: 'Hello' },
    });
    expect(wrapper.findAll('article')).toHaveLength(1);
    expect(wrapper.get('textarea').element.value).toBe('');
  });

  it('retries a recorded version and clears account data on access loss', async () => {
    await open([row]);
    configurationRequest.mockRejectedValueOnce({ status: 409 });
    await wrapper.get('article button').trigger('click');
    await flushPromises();
    expect(configurationRequest.mock.calls[1][0]).toMatchObject({
      path: 'email-edge/deliveries/letter',
      method: 'PATCH',
      body: { expected_version: 2, schema_version: 1, action_type: 'retry' },
    });
    expect(wrapper.text()).toContain('EMAIL_EDGE.CONFLICT');
    configurationRequest.mockRejectedValueOnce({ status: 403 });
    await wrapper.get('button').trigger('click');
    await flushPromises();
    expect(wrapper.find('form').exists()).toBe(false);
    expect(wrapper.find('article').exists()).toBe(false);
    expect(wrapper.text()).toContain('EMAIL_EDGE.DENIED');
  });
});
