import { flushPromises, mount } from '@vue/test-utils';
import { configurationRequest } from '../configuration';
import Panel from '../operations/R21-F32.vue';

vi.mock('../configuration', () => ({ configurationRequest: vi.fn() }));
describe('PluginRuntime panel', () => {
  let wrapper;
  beforeEach(async () => {
    configurationRequest.mockReset();
    vi.stubGlobal('crypto', { randomUUID: () => 'request-identifier' });
    configurationRequest.mockResolvedValueOnce({
      items: [
        {
          id: 'abc',
          version: 2,
          enabled: true,
          slug: 'triage',
          capabilities: ['read_tickets'],
          manifest: 'signed',
          origin: 'https://widget.example.test',
        },
      ],
      actor_id: 4,
    });
    wrapper = mount(Panel, { props: { accountId: 7 } });
    await flushPromises();
  });
  afterEach(() => {
    wrapper.unmount();
    vi.unstubAllGlobals();
  });
  it('sends the current version when disabling and shows conflicts', async () => {
    configurationRequest.mockRejectedValueOnce({ status: 409 });
    await wrapper.get('article button').trigger('click');
    await flushPromises();
    expect(configurationRequest).toHaveBeenLastCalledWith(
      expect.objectContaining({
        path: 'plugin-runtime/extensions/abc',
        method: 'PATCH',
        body: { schema_version: 1, expected_version: 2, enabled: false },
      })
    );
    expect(wrapper.find('[role="alert"]').exists()).toBe(true);
  });
  it('discards local records on account switch', async () => {
    configurationRequest.mockRejectedValueOnce({ status: 403 });
    await wrapper.setProps({ accountId: 8 });
    await flushPromises();
    expect(wrapper.find('article').exists()).toBe(false);
    expect(configurationRequest).toHaveBeenLastCalledWith(
      expect.objectContaining({ accountId: 8 })
    );
  });
  it('binds each grant to the selected scopes and removes the iframe on revoke', async () => {
    await wrapper.get('#thread-38').setValue('9');
    await wrapper.findAll('article button')[2].trigger('click');
    expect(wrapper.get('iframe').attributes('referrerpolicy')).toBe(
      'no-referrer'
    );
    configurationRequest.mockResolvedValueOnce({
      id: 'abc',
      version: 3,
      enabled: false,
    });
    await wrapper.get('article button').trigger('click');
    await flushPromises();
    expect(wrapper.find('iframe').exists()).toBe(false);
  });
  it('does not process requests from unrelated windows', async () => {
    await wrapper.get('#thread-38').setValue('9');
    await wrapper.findAll('article button')[2].trigger('click');
    window.dispatchEvent(
      new MessageEvent('message', {
        origin: 'https://widget.example.test',
        source: window,
        data: { type: 'read_tickets' },
      })
    );
    await flushPromises();
    expect(configurationRequest).toHaveBeenCalledTimes(1);
  });
});
