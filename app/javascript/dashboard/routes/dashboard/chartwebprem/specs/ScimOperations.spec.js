import { flushPromises, mount } from '@vue/test-utils';
import { configurationRequest } from '../configuration';
import ScimOperations from '../operations/R21-F27.vue';

vi.mock('../configuration', () => ({ configurationRequest: vi.fn() }));

const row = {
  id: 'binding1',
  user_id: 15,
  provider: 'oidc',
  issuer: 'https://identity.example.test',
  group_mappings: { sales: 'editor' },
  version: 2,
  active: true,
};

describe('SCIM operator access', () => {
  let wrapper;
  async function open(items = [row]) {
    configurationRequest.mockResolvedValueOnce({ items });
    wrapper = mount(ScimOperations, { props: { accountId: 7 } });
    await flushPromises();
  }
  async function press(label) {
    const button = wrapper
      .findAll('button')
      .find(item => item.text() === 'SCIM_OPS.' + label);
    await button.trigger('click');
    await flushPromises();
  }
  beforeEach(() => {
    vi.stubGlobal('crypto', { randomUUID: vi.fn(() => 'key1') });
  });
  afterEach(() => {
    wrapper.unmount();
    configurationRequest.mockReset();
    vi.unstubAllGlobals();
  });

  it('keeps an uncertain request key and clears the external subject when access is denied', async () => {
    await open([]);
    expect(wrapper.text()).toContain('SCIM_OPS.EMPTY');
    const inputs = wrapper.findAll('input');
    await inputs[0].setValue('15');
    await inputs[1].setValue(row.issuer);
    await inputs[2].setValue('operator-5');
    await inputs[3].setValue('support');
    configurationRequest.mockRejectedValueOnce({ status: 503 });
    await wrapper.get('form').trigger('submit');
    await flushPromises();
    expect(wrapper.text()).toContain('SCIM_OPS.FAILED');
    configurationRequest.mockRejectedValueOnce({ status: 403 });
    await wrapper.get('form').trigger('submit');
    await flushPromises();
    expect(crypto.randomUUID).toHaveBeenCalledTimes(1);
    expect(configurationRequest.mock.calls[2][0]).toMatchObject({
      key: 'key1',
      accountId: 7,
      method: 'POST',
      body: { user_id: 15, group_mappings: { support: 'viewer' } },
    });
    expect(wrapper.find('form').exists()).toBe(false);
    expect(wrapper.text()).toContain('SCIM_OPS.DENIED');
  });

  it('confirms membership removal and refuses to hide a stale version', async () => {
    await open();
    await press('REMOVE');
    expect(configurationRequest).toHaveBeenCalledTimes(1);
    await press('CANCEL');
    await press('REMOVE');
    configurationRequest.mockRejectedValueOnce({ status: 409 });
    await press('CONFIRM');
    expect(configurationRequest.mock.calls[1][0]).toMatchObject({
      method: 'DELETE',
      path: 'sso-scim/bindings/binding1',
      body: { schema_version: 1, expected_version: 2 },
    });
    expect(wrapper.text()).toContain('SCIM_OPS.CONFLICT');
    expect(wrapper.find('article').exists()).toBe(true);
  });

  it('updates only group mappings with the selected version', async () => {
    await open();
    await press('EDIT');
    await wrapper.get('select').setValue('auditor');
    configurationRequest
      .mockResolvedValueOnce({})
      .mockResolvedValueOnce({ items: [row] });
    await wrapper.get('form').trigger('submit');
    await flushPromises();
    expect(configurationRequest.mock.calls[1][0].body).toEqual({
      schema_version: 1,
      expected_version: 2,
      group_mappings: { sales: 'auditor' },
    });
  });
});
