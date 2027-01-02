import { flushPromises, mount } from '@vue/test-utils';
import { configurationRequest } from '../configuration';
import Panel from '../operations/R21-F31.vue';

vi.mock('../configuration', () => ({ configurationRequest: vi.fn() }));

describe('SovereignBundle', () => {
  let wrapper;
  beforeEach(() => {
    configurationRequest.mockReset();
    vi.stubGlobal('crypto', { randomUUID: vi.fn(() => 'request-id') });
  });
  afterEach(() => {
    wrapper?.unmount();
    vi.unstubAllGlobals();
  });

  async function start(items = []) {
    configurationRequest.mockResolvedValueOnce({ items });
    wrapper = mount(Panel, { props: { accountId: 7 } });
    await flushPromises();
  }

  it('clears the previous account on an access error', async () => {
    await start();
    configurationRequest.mockRejectedValueOnce({ status: 403 });
    await wrapper.setProps({ accountId: 8 });
    await flushPromises();
    expect(wrapper.find('[role="alert"]').exists()).toBe(true);
    expect(configurationRequest).toHaveBeenLastCalledWith(
      expect.objectContaining({ accountId: 8 })
    );
  });

  const row = {
    id: 'r1',
    version: 1,
    stage: 'verified',
    release: { version: '1.2.3' },
  };
  it('registers a manifest and confirms a versioned install plan', async () => {
    await start();
    await wrapper.get('textarea').setValue('{"signature":"signed"}');
    configurationRequest.mockResolvedValueOnce(row);
    await wrapper.get('form').trigger('submit');
    await flushPromises();
    expect(configurationRequest).toHaveBeenLastCalledWith(
      expect.objectContaining({
        method: 'POST',
        key: 'request-id',
        body: { schema_version: 1, manifest: { signature: 'signed' } },
      })
    );
    await wrapper.get('article button').trigger('click');
    configurationRequest.mockResolvedValueOnce({
      ...row,
      stage: 'pending',
      plan: { signature: 'transfer' },
    });
    await wrapper.get('article button').trigger('click');
    await flushPromises();
    expect(configurationRequest).toHaveBeenLastCalledWith(
      expect.objectContaining({
        method: 'PATCH',
        body: { schema_version: 1, expected_version: 1, action_name: 'apply' },
      })
    );
    expect(wrapper.get('pre').text()).toContain('transfer');
  });
  it('does not submit malformed input', async () => {
    await start();
    await wrapper.get('textarea').setValue('{');
    await wrapper.get('form').trigger('submit');
    await flushPromises();
    expect(configurationRequest).toHaveBeenCalledTimes(1);
    expect(wrapper.find('[role="alert"]').exists()).toBe(true);
  });
});
