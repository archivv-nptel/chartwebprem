import { flushPromises, mount } from '@vue/test-utils';
import { ref } from 'vue';
import { useAccount } from 'dashboard/composables/useAccount';
import { useAdmin } from 'dashboard/composables/useAdmin';
import { configurationRequest } from '../configuration';
import CrmContext from '../CrmContext.vue';

vi.mock('dashboard/composables/useAccount', () => ({ useAccount: vi.fn() }));
vi.mock('dashboard/composables/useAdmin', () => ({ useAdmin: vi.fn() }));
vi.mock('../configuration', () => ({ configurationRequest: vi.fn() }));
describe('read-only CRM context', () => {
  let wrapper;
  let accountId;
  let isAdmin;
  const data = () => ({
    observed_at: Math.floor(Date.now() / 1000),
    company: 'West',
    facts: { tier: 'pro', annual_revenue_minor: 900000, currency: 'EUR' },
  });
  beforeEach(() => {
    accountId = ref(1);
    isAdmin = ref(true);
    useAccount.mockReturnValue({ accountId });
    useAdmin.mockReturnValue({ isAdmin });
    wrapper = mount(CrmContext, { props: { conversationId: 5 } });
  });
  afterEach(() => {
    wrapper.unmount();
    vi.useRealTimers();
    vi.clearAllMocks();
  });
  it('aborts the previous account and discards even a late successful response', async () => {
    let release;
    configurationRequest.mockImplementationOnce(
      () =>
        new Promise(resolve => {
          release = resolve;
        })
    );
    await wrapper.get('button').trigger('click');
    const { signal, path } = configurationRequest.mock.calls[0][0];
    expect(path).toBe('crm-sidebar/profiles/conversations/5');
    accountId.value = 2;
    expect(signal.aborted).toBe(true);
    release(data());
    await flushPromises();
    expect(wrapper.text()).not.toContain('West');
  });
  it('clears the displayed revenue on conversation change or role loss', async () => {
    configurationRequest.mockResolvedValue(data());
    await wrapper.get('button').trigger('click');
    await flushPromises();
    expect(wrapper.text()).toContain('West');
    expect(wrapper.text()).toContain('9,000');
    await wrapper.setProps({ conversationId: 6 });
    expect(wrapper.text()).not.toContain('West');
    isAdmin.value = false;
    await flushPromises();
    expect(wrapper.find('button').exists()).toBe(false);
  });
  it('expires current data and permits a retry after a rejection', async () => {
    vi.useFakeTimers({ toFake: ['Date', 'setTimeout', 'clearTimeout'] });
    configurationRequest
      .mockRejectedValueOnce({ status: 403 })
      .mockResolvedValueOnce(data());
    await wrapper.get('button').trigger('click');
    await flushPromises();
    expect(wrapper.get('[role="alert"]').text()).toContain('DENIED');
    await wrapper.get('button').trigger('click');
    await flushPromises();
    expect(wrapper.text()).toContain('West');
    await vi.advanceTimersByTimeAsync(301000);
    expect(wrapper.text()).not.toContain('West');
    expect(wrapper.get('[role="alert"]').text()).toContain('STALE');
  });
});
