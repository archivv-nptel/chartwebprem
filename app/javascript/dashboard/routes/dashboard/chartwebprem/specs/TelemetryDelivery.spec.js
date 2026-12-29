import { flushPromises, mount } from '@vue/test-utils';
import Panel from '../operations/R21-F11.vue';
import { configurationRequest } from '../configuration';

vi.mock('../configuration', () => ({ configurationRequest: vi.fn() }));
describe('telemetry delivery', () => {
  const state = {
    enabled: true,
    queued: 0,
    overflow: 0,
    delivery: { failed: 1, corrupt: 1 },
    windows: [],
  };
  let view;
  beforeEach(async () => {
    configurationRequest.mockResolvedValueOnce(state);
    view = mount(Panel, { props: { accountId: 9 } });
    await flushPromises();
  });
  afterEach(() => {
    view.unmount();
    configurationRequest.mockReset();
  });
  it('retries only failed rows and refetches the account totals', async () => {
    expect(view.get('[role=alert]').text()).toContain('R07_DELIVERY.REVIEW');
    configurationRequest
      .mockResolvedValueOnce({ requeued: 1 })
      .mockResolvedValueOnce({
        ...state,
        delivery: { pending: 1, corrupt: 1 },
      });
    await view.findAll('button')[1].trigger('click');
    await flushPromises();
    expect(configurationRequest.mock.calls[1][0]).toMatchObject({
      accountId: 9,
      path: 'telemetry-slo/windows/retry',
      method: 'POST',
      body: { schema_version: 1 },
    });
    expect(view.findAll('button')).toHaveLength(1);
    expect(view.get('[role=alert]').text()).toContain('R07_DELIVERY.REVIEW');
  });
  it('hides previous delivery data if access changes', async () => {
    configurationRequest.mockRejectedValueOnce({ status: 403 });
    await view.get('button').trigger('click');
    await flushPromises();
    expect(view.text()).toContain('R07_DELIVERY.DENIED');
    expect(view.text()).not.toContain('R07_DELIVERY.TOTALS');
  });
});
