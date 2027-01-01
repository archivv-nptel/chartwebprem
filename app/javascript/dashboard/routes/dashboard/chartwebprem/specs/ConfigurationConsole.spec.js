import { flushPromises, mount } from '@vue/test-utils';
import { ref } from 'vue';
import Auth from 'dashboard/api/auth';
import { useAccount } from 'dashboard/composables/useAccount';
import ConfigurationConsole from '../ConfigurationConsole.vue';

vi.mock('dashboard/composables/useAccount', () => ({ useAccount: vi.fn() }));
vi.mock('dashboard/api/auth', () => ({
  default: { getAuthData: vi.fn() },
}));

const catalog = {
  features: Array.from({ length: 80 }, (_, i) => ({
    id: `R21-F${i + 1}`,
    label: `Feature ${i + 1}`,
    path: `feature-${i + 1}`,
  })),
};
const row = {
  id: 'record-1',
  entity_key: 'workflow.1',
  version: 3,
  status: 'active',
  payload: { name: 'personal' },
};
const reply = (data, status = 200) => ({
  json: async () => data,
  ok: status >= 200 && status < 300,
  status,
});

describe('ConfigurationConsole', () => {
  let wrapper;
  let accountId;
  const send = vi.fn();
  const open = async (items = []) => {
    send.mockResolvedValueOnce(reply(catalog));
    send.mockResolvedValueOnce(reply({ items, usage: items.length }));
    wrapper = mount(ConfigurationConsole, { props: { batch: 16 } });
    await flushPromises();
  };
  const press = async label => {
    const button = wrapper.findAll('button').find(b => b.text() === label);
    await button.trigger('click');
    await flushPromises();
  };
  const submit = async () => {
    await wrapper.get('form').trigger('submit');
    await flushPromises();
  };
  beforeEach(() => {
    vi.stubGlobal('fetch', send);
    accountId = ref(9);
    useAccount.mockReturnValue({ accountId });
    Auth.getAuthData.mockReturnValue({
      'access-token': 'session',
      client: 'app',
      uid: 'agent',
    });
  });
  afterEach(() => {
    wrapper.unmount();
    vi.unstubAllGlobals();
    vi.resetAllMocks();
  });

  it('opens the importer during a slow initial read and ignores the stale response', async () => {
    let finish;
    send.mockResolvedValueOnce(reply(catalog)).mockImplementationOnce(
      () =>
        new Promise(resolve => {
          finish = resolve;
        })
    );
    wrapper = mount(ConfigurationConsole, { props: { batch: 4 } });
    await flushPromises();
    const signal = send.mock.calls[1][1].signal;
    const button = wrapper
      .findAll('button')
      .find(b => b.text().includes('R21-F19'));
    expect(button.element.disabled).toBe(false);
    send.mockResolvedValueOnce(reply({ items: [], usage: 0 }));
    send.mockResolvedValue(reply({ items: [], inboxes: [], templates: {} }));
    await button.trigger('click');
    await flushPromises();
    expect(signal.aborted).toBe(true);
    expect(wrapper.get('a[href$="/contact-imports"]').attributes('href')).toBe(
      '/app/accounts/9/chartwebprem/contact-imports'
    );
    finish(reply({ items: [row], usage: 1 }));
    await flushPromises();
    expect(wrapper.text()).not.toContain(row.entity_key);
  });

  it('keeps feature switching locked during a pending write', async () => {
    await open();
    await wrapper.get('input').setValue(row.entity_key);
    await wrapper.get('textarea').setValue(JSON.stringify(row.payload));
    let finish;
    send.mockImplementationOnce(
      () =>
        new Promise(resolve => {
          finish = resolve;
        })
    );
    await submit();
    const button = wrapper
      .findAll('button')
      .find(b => b.text().includes('R21-F77'));
    expect(button.element.disabled).toBe(true);
    finish(reply({}, 409));
    await flushPromises();
    expect(button.element.disabled).toBe(false);
  });

  it('loads only the requested batch with dashboard credentials and account scope', async () => {
    await open();
    expect(wrapper.text()).toContain('Feature 80');
    expect(wrapper.text()).not.toContain('Feature 75');
    expect(wrapper.text()).toContain('CW_CONFIG.EMPTY');
    const [url, options] = send.mock.calls[1];
    expect(url).toBe('/api/v2/chartwebprem/feature-76?account_id=9&page=1');
    expect(options.headers).toMatchObject({
      'access-token': 'session',
      client: 'app',
      uid: 'agent',
    });
    expect(options.cache).toBe('no-store');
  });

  it('reuses the idempotency key on uncertain writes and clears the editor on success', async () => {
    await open();
    await wrapper.get('input').setValue(row.entity_key);
    await wrapper.get('textarea').setValue('{');
    await submit();
    expect(wrapper.text()).toContain('CW_CONFIG.INVALID');
    expect(send).toHaveBeenCalledTimes(2);
    await wrapper.get('textarea').setValue(JSON.stringify(row.payload));
    send.mockRejectedValueOnce(new Error('lost response'));
    await submit();
    expect(wrapper.text()).toContain('CW_CONFIG.ERROR');
    send
      .mockResolvedValueOnce(reply(row))
      .mockResolvedValueOnce(reply({ items: [row], usage: 1 }));
    await submit();
    const first = send.mock.calls[2][1].headers['Idempotency-Key'];
    expect(first).toBeTruthy();
    expect(send.mock.calls[3][1].headers['Idempotency-Key']).toBe(first);
    expect(wrapper.get('textarea').element.value).toBe('');
    expect(wrapper.text()).toContain('workflow.1');
  });

  it('retains a stale edit on 409 and requires explicit deletion confirmation', async () => {
    await open([row]);
    await press('CW_CONFIG.EDIT');
    await wrapper.get('select').setValue('degraded');
    send.mockResolvedValueOnce(reply({}, 409));
    await submit();
    expect(wrapper.text()).toContain('CW_CONFIG.CONFLICT');
    expect(JSON.parse(send.mock.calls[2][1].body)).toMatchObject({
      expected_version: 3,
      status: 'degraded',
    });
    expect(wrapper.get('textarea').element.value).toContain('personal');
    await press('CW_CONFIG.CANCEL');
    await press('CW_CONFIG.DELETE');
    expect(send).toHaveBeenCalledTimes(3);
    send
      .mockResolvedValueOnce(reply(null, 204))
      .mockResolvedValueOnce(reply({ items: [], usage: 1 }));
    await press('CW_CONFIG.CONFIRM');
    expect(send.mock.calls[3][1].method).toBe('DELETE');
    expect(JSON.parse(send.mock.calls[3][1].body)).toEqual({
      expected_version: 3,
    });
    expect(wrapper.text()).toContain('CW_CONFIG.EMPTY');
  });

  it('clears previous account data and cancels stale requests', async () => {
    await open([row]);
    await press('CW_CONFIG.EDIT');
    let finish;
    send.mockImplementationOnce(
      () =>
        new Promise(resolve => {
          finish = resolve;
        })
    );
    accountId.value = 10;
    await flushPromises();
    expect(wrapper.text()).not.toContain('workflow.1');
    send.mockResolvedValueOnce(reply({}, 403));
    accountId.value = 11;
    await flushPromises();
    expect(send.mock.calls[2][1].signal.aborted).toBe(true);
    finish(reply(catalog));
    await flushPromises();
    expect(wrapper.text()).toContain('CW_CONFIG.DENIED');
    expect(wrapper.find('form').exists()).toBe(false);
    expect(send).toHaveBeenCalledTimes(4);
  });
});
