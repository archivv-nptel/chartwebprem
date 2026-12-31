import { flushPromises, mount } from '@vue/test-utils';
import { configurationRequest } from '../configuration';
import BillingOverview from '../operations/R21-F20.vue';

vi.mock('../configuration', () => ({ configurationRequest: vi.fn() }));

const empty = {
  plan: {
    tier: 'free',
    quota: 1000,
    status: 'unsubscribed',
    from: '2026-12-01T00:00:00Z',
    until: '2027-01-01T00:00:00Z',
  },
  units: 0,
  invoices: [],
};

const active = {
  ...empty,
  units: 1001,
  overage_units: 1,
  portal_available: true,
  invoices: [
    {
      invoice: 'in_current',
      status: 'paid',
      paid: 450,
      credits: 100,
      adjusted_total: 350,
      currency: 'usd',
    },
  ],
};

describe('Billing overview', () => {
  let wrapper;
  async function open(value) {
    configurationRequest.mockResolvedValueOnce(value);
    wrapper = mount(BillingOverview, { props: { accountId: 37 } });
    await flushPromises();
  }
  async function press(index = 0) {
    await wrapper.findAll('button')[index].trigger('click');
    await flushPromises();
  }

  afterEach(() => {
    wrapper.unmount();
    configurationRequest.mockReset();
    vi.unstubAllGlobals();
  });

  it('shows empty and offline states without a portal button', async () => {
    await open({ ...empty, degraded: true });
    expect(wrapper.text()).toContain('BILLING_OVERVIEW.NO_USAGE');
    expect(wrapper.text()).toContain('BILLING_OVERVIEW.NO_INVOICES');
    expect(wrapper.text()).toContain('BILLING_OVERVIEW.OFFLINE');
    expect(wrapper.findAll('button')).toHaveLength(1);
  });

  it('caps the progress indicator and clears invoices immediately when access is revoked', async () => {
    await open(active);
    expect(wrapper.get('progress').element.value).toBe(1000);
    expect(wrapper.text()).toContain('BILLING_OVERVIEW.OVER');
    expect(wrapper.get('article').text()).toContain('in_current');
    configurationRequest.mockRejectedValueOnce({ status: 403 });
    await press();
    expect(wrapper.get('[role="alert"]').text()).toBe(
      'BILLING_OVERVIEW.DENIED'
    );
    expect(wrapper.find('article').exists()).toBe(false);
    expect(wrapper.find('progress').exists()).toBe(false);
  });

  it('discards a late account response even if the transport ignores cancellation', async () => {
    let finish;
    const pending = new Promise(resolve => {
      finish = resolve;
    });
    await open(pending);
    const first = configurationRequest.mock.calls[0][0];
    expect(first.accountId).toBe(37);
    configurationRequest.mockResolvedValueOnce(empty);
    await wrapper.setProps({ accountId: 64 });
    await flushPromises();
    expect(first.signal.aborted).toBe(true);
    expect(configurationRequest.mock.calls[1][0].accountId).toBe(64);
    finish(active);
    await flushPromises();
    expect(wrapper.text()).toContain('BILLING_OVERVIEW.NO_INVOICES');
    expect(wrapper.find('article').exists()).toBe(false);
  });

  it('refuses a lookalike portal and reuses the session key only for a retry', async () => {
    vi.stubGlobal('crypto', {
      randomUUID: vi
        .fn()
        .mockReturnValueOnce('key1')
        .mockReturnValueOnce('key2'),
    });
    await open(active);
    configurationRequest.mockResolvedValueOnce({
      url: 'https://billing.stripe.com.example.org/',
    });
    await press(1);
    expect(wrapper.get('[role="alert"]').text()).toBe(
      'BILLING_OVERVIEW.UNAVAILABLE'
    );
    expect(configurationRequest.mock.calls[1][0]).toMatchObject({
      accountId: 37,
      method: 'POST',
      key: 'key1',
      body: { schema_version: 1 },
    });
    configurationRequest
      .mockResolvedValueOnce(active)
      .mockRejectedValueOnce({ status: 409 });
    await press();
    await press(1);
    expect(configurationRequest.mock.calls[3][0].key).toBe('key1');
    expect(wrapper.get('[role="alert"]').text()).toBe(
      'BILLING_OVERVIEW.CONFLICT'
    );
    configurationRequest
      .mockResolvedValueOnce(active)
      .mockRejectedValueOnce({ status: 503 });
    await wrapper.setProps({ accountId: 85 });
    await flushPromises();
    await press(1);
    expect(configurationRequest.mock.calls[5][0].key).toBe('key2');
  });
});
