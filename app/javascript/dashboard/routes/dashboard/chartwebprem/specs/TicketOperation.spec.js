import { flushPromises, mount } from '@vue/test-utils';
import TicketOperation from '../TicketOperation.vue';

vi.mock('dashboard/api/auth', () => ({
  default: { getAuthData: () => ({ 'access-token': 'member' }) },
}));
describe('TicketOperation', () => {
  let wrapper;
  const send = vi.fn();
  async function submit() {
    await wrapper.get('form').trigger('submit');
    await flushPromises();
  }
  beforeEach(async () => {
    vi.stubGlobal('fetch', send);
    wrapper = mount(TicketOperation, {
      props: {
        accountId: 7,
        item: { id: 'abc', version: 2 },
        feature: { path: 'tickets', label: 'Assignment', id: 'F' },
      },
    });
    await wrapper.get('input').setValue('8');
    await submit();
    expect(send).not.toHaveBeenCalled();
  });
  afterEach(() => {
    wrapper.unmount();
    vi.unstubAllGlobals();
    vi.resetAllMocks();
  });
  it('requires confirmation and reuses the request key on network loss', async () => {
    send.mockRejectedValueOnce(new Error('lost')).mockResolvedValueOnce({
      ok: true,
      json: async () => ({ result: '<img src=x>' }),
    });
    await submit();
    expect(wrapper.find('[role=alert]').exists()).toBe(true);
    await submit();
    const [url, options] = send.mock.calls[0];
    expect(url).toContain('tickets/abc/operations?account_id=7');
    expect(options.headers['Idempotency-Key']).toBeTruthy();
    expect(send.mock.calls[1][1].headers['Idempotency-Key']).toEqual(
      options.headers['Idempotency-Key']
    );
    expect(JSON.parse(options.body)).toEqual({
      conversation_id: 8,
      expected_version: 2,
    });
    expect(wrapper.get('pre').text()).toContain('<img src=x>');
    expect(wrapper.find('img').exists()).toBe(false);
  });
  it('forgets the ticket during account changes', async () => {
    await wrapper.setProps({ accountId: 9 });
    expect(wrapper.get('input').element.value).toBe('');
    await submit();
    expect(send).not.toHaveBeenCalled();
  });
  it('shows conflicts without auto-resubmission', async () => {
    send.mockResolvedValueOnce({ ok: false, status: 409 });
    await submit();
    expect(send).toHaveBeenCalledTimes(1);
    expect(wrapper.text()).toContain('CW_CONFIG.OPERATION_CONFLICT');
  });
});
