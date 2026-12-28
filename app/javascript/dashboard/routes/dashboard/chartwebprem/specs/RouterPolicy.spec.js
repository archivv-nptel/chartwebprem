import { flushPromises, mount } from '@vue/test-utils';
import RouterPolicy from '../operations/R21-F10.vue';
import { configurationRequest } from '../configuration';

vi.mock('../configuration', () => ({ configurationRequest: vi.fn() }));
describe('routing policy panel', () => {
  let view;
  const model = {
    id: 'allowed',
    cost_per_1k: 0.1,
    latency_ms: 50,
    quality_score: 0.8,
  };
  const policy = {
    id: 'policy',
    version: 7,
    payload: { name: 'Trial', candidates: [model], dlp_mode: 'block' },
  };
  const render = async () => {
    view = mount(RouterPolicy, { props: { accountId: 15 } });
    await flushPromises();
  };
  afterEach(() => {
    view.unmount();
    configurationRequest.mockReset();
  });
  it('exposes no input when the initial request is denied', async () => {
    configurationRequest.mockRejectedValueOnce({ status: 403 });
    await render();
    expect(view.get('[role="alert"]').text()).toContain('DENIED');
    expect(view.find('textarea').exists()).toBe(false);
  });
  it('binds requests to the saved version and reuses the key on an ambiguous failure', async () => {
    configurationRequest.mockResolvedValueOnce({
      policies: [policy],
      models: [model],
      max_cost_per_1k: 0.3,
    });
    await render();
    await view.get('[aria-pressed]').trigger('click');
    await view.get('textarea').setValue('example');
    configurationRequest.mockRejectedValueOnce({ status: 503 });
    const submit = () => view.findAll('form')[1].trigger('submit');
    await submit();
    await flushPromises();
    const initial = configurationRequest.mock.calls[1][0];
    expect(initial.body).toEqual({
      schema_version: 1,
      expected_version: 7,
      prompt: 'example',
    });
    configurationRequest.mockResolvedValueOnce({
      content: '<b>reply</b>',
      model: model.id,
    });
    await submit();
    await flushPromises();
    expect(configurationRequest.mock.calls[2][0].key).toBe(initial.key);
    expect(view.get('textarea').element.value).toBe('');
    expect(view.text()).toContain('<b>reply</b>');
    expect(view.find('b').exists()).toBe(false);
    await view.get('input').setValue('unsaved');
    expect(view.find('textarea').exists()).toBe(false);
  });
});
