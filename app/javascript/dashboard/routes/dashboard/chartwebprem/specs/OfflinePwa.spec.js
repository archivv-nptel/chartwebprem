import { flushPromises, mount } from '@vue/test-utils';
import { configurationRequest } from '../configuration';
import Panel from '../operations/R21-F34.vue';

vi.mock('../configuration', () => ({ configurationRequest: vi.fn() }));
describe('OfflinePwa panel', () => {
  let wrapper;
  beforeEach(async () => {
    configurationRequest.mockReset();
    vi.stubGlobal('crypto', { randomUUID: () => 'request-identifier' });
    configurationRequest.mockResolvedValueOnce({
      items: [
        {
          id: 'abc',
          version: 2,
          push_enabled: true,
          device_id: 'phone-1234567890123',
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
        path: 'offline-pwa/devices/abc',
        method: 'PATCH',
        body: { schema_version: 1, expected_version: 2, push_enabled: false },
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
});
