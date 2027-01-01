import { flushPromises, mount } from '@vue/test-utils';
import { configurationRequest } from '../configuration';
import Panel from '../operations/R21-F30.vue';

vi.mock('../configuration', () => ({ configurationRequest: vi.fn() }));

describe('NeuralOcr', () => {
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

  it('keeps the retry key and escapes the returned text', async () => {
    await start();
    await wrapper.get('input').setValue('9');
    configurationRequest.mockRejectedValueOnce({ status: 503 });
    await wrapper.get('form').trigger('submit');
    await flushPromises();
    configurationRequest
      .mockResolvedValueOnce({ id: 'r1', engine: 'surya' })
      .mockResolvedValueOnce({
        result: { markdown: '<img src=x>', words: [], confidence: 0.9 },
      });
    await wrapper.get('form').trigger('submit');
    await flushPromises();
    expect(configurationRequest).toHaveBeenNthCalledWith(
      3,
      expect.objectContaining({
        key: 'request-id',
        method: 'POST',
        body: { schema_version: 1, attachment_id: 9 },
      })
    );
    expect(crypto.randomUUID).toHaveBeenCalledTimes(1);
    expect(wrapper.get('pre').text()).toBe('<img src=x>');
    expect(wrapper.find('img').exists()).toBe(false);
  });
  it('retrieves an existing result from its scoped path', async () => {
    await start([{ id: 'r1', engine: 'surya' }]);
    configurationRequest.mockResolvedValueOnce({
      result: { markdown: 'Line', words: [] },
    });
    await wrapper.get('fieldset button[type="button"]').trigger('click');
    await flushPromises();
    expect(configurationRequest).toHaveBeenLastCalledWith(
      expect.objectContaining({ path: 'neural-ocr/jobs/r1' })
    );
    expect(wrapper.text()).toContain('Line');
  });
});
