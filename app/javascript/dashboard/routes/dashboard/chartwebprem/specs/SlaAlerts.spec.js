import { mount, flushPromises } from '@vue/test-utils';
import { emitter } from 'shared/helpers/mitt';
import { BUS_EVENTS } from 'shared/constants/busEvents';
import SlaAlerts from '../SlaAlerts.vue';

vi.mock('dashboard/api/auth', () => ({
  default: { getAuthData: () => ({ 'access-token': 'member' }) },
}));
describe('SlaAlerts', () => {
  const send = vi.fn();
  const response = alerts => ({ ok: true, json: async () => ({ alerts }) });
  const row = {
    id: 'receipt',
    conversation_id: 37,
    deadline: new Date(Date.now() + 60000).toISOString(),
  };
  let wrapper;
  beforeEach(async () => {
    vi.stubGlobal('fetch', send);
    send.mockResolvedValueOnce(response([row]));
    wrapper = mount(SlaAlerts, {
      props: {
        accountId: 5,
        item: { id: 'policy', version: 1 },
        feature: { path: 'sla' },
      },
    });
    await flushPromises();
  });
  afterEach(() => {
    wrapper.unmount();
    vi.unstubAllGlobals();
    vi.resetAllMocks();
  });
  it('confirms an acknowledgement with a fresh server read', async () => {
    expect(wrapper.get('a').attributes('href')).toEqual(
      '/app/accounts/5/conversations/37'
    );
    send
      .mockResolvedValueOnce({ ok: true, status: 204 })
      .mockResolvedValueOnce(response([]));
    await wrapper.get('button').trigger('click');
    await flushPromises();
    expect(send.mock.calls[1][0]).toContain(
      'sla/policy/alerts/receipt/acknowledge?account_id=5'
    );
    expect(send.mock.calls[1][1].method).toEqual('POST');
    expect(wrapper.find('a').exists()).toBe(false);
  });
  it('ignores foreign events and clears access on reconnect and revocation', async () => {
    emitter.emit('chartwebprem.sla_risk', {
      account_id: 7,
      configuration_id: 'policy',
    });
    expect(send).toHaveBeenCalledTimes(1);
    send.mockResolvedValueOnce({ ok: false, status: 403 });
    emitter.emit(BUS_EVENTS.WEBSOCKET_RECONNECT);
    await flushPromises();
    expect(wrapper.get('section').isVisible()).toBe(false);
  });
});
