import { flushPromises, mount } from '@vue/test-utils';
import { configurationRequest } from '../configuration';
import ContactImports from '../operations/R21-F19.vue';

vi.mock('../configuration', () => ({ configurationRequest: vi.fn() }));

const catalog = {
  items: [],
  templates: {
    saas_support: {
      label: 'SaaS support',
      fields: ['email', 'name', 'external_id'],
    },
  },
  inboxes: [[56, 'Customers']],
};

describe('Contact imports', () => {
  let wrapper;
  const open = async (data = catalog) => {
    configurationRequest.mockResolvedValueOnce(data);
    wrapper = mount(ContactImports, { props: { accountId: 7 } });
    await flushPromises();
  };
  const click = async text => {
    const button = wrapper.findAll('button').find(b => b.text() === text);
    await button.trigger('click');
    await flushPromises();
  };
  afterEach(() => {
    wrapper.unmount();
    vi.resetAllMocks();
  });

  it('does not send data without a destination and clears a preview on source change', async () => {
    await open({ ...catalog, inboxes: [] });
    expect(wrapper.find('fieldset').exists()).toBe(false);
    configurationRequest.mockResolvedValueOnce(catalog);
    await click('IMPORT_FLOW.RELOAD');
    configurationRequest.mockResolvedValueOnce({ valid_count: 2, errors: [] });
    await click('IMPORT_FLOW.PREVIEW');
    expect(configurationRequest).toHaveBeenLastCalledWith(
      expect.objectContaining({
        accountId: 7,
        path: 'onboarding-importer/imports/dry_run',
        body: {
          inbox_id: 56,
          schema_version: 1,
          template_key: 'saas_support',
          sample: true,
        },
      })
    );
    expect(wrapper.text()).toContain('IMPORT_FLOW.SAVE');
    await wrapper.get('[type=checkbox]').setValue(false);
    expect(wrapper.text()).not.toContain('IMPORT_FLOW.SAVE');
    expect(wrapper.get('[type=file]').exists()).toBe(true);
  });

  it('keeps one key on a retry and forgets the contact source on permission loss', async () => {
    await open();
    configurationRequest.mockResolvedValueOnce({ valid_count: 2, errors: [] });
    await click('IMPORT_FLOW.PREVIEW');
    configurationRequest.mockRejectedValueOnce({ status: 503 });
    await click('IMPORT_FLOW.SAVE');
    const key = configurationRequest.mock.lastCall[0].key;
    expect(key).toBeTruthy();
    configurationRequest.mockRejectedValueOnce({ status: 403 });
    await click('IMPORT_FLOW.SAVE');
    expect(configurationRequest.mock.lastCall[0].key).toBe(key);
    expect(wrapper.get('[role=alert]').text()).toBe('IMPORT_FLOW.DENIED');
    expect(wrapper.find('fieldset').exists()).toBe(false);
  });

  it('blocks starting an import during degraded mode', async () => {
    const item = { id: 'ref', version: 4, payload: { stage: 'paused' } };
    await open({ ...catalog, items: [item], degraded: true });
    const button = wrapper
      .findAll('button')
      .find(b => b.text() === 'IMPORT_FLOW.START');
    expect(button.element.disabled).toBe(true);
    expect(wrapper.get('article').text()).toContain('IMPORT_FLOW.DISCARD');
  });
});
