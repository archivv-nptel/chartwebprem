import { flushPromises, mount } from '@vue/test-utils';
import { configurationRequest } from '../configuration';
import SealedVault from '../operations/R21-F18.vue';

vi.mock('../configuration', () => ({ configurationRequest: vi.fn() }));
const row = {
  id: 'sealed',
  version: 4,
  payload: { vault_id: 'vault', epoch: 6 },
};

describe('Sealed vault', () => {
  let wrapper;
  const click = async name => {
    const target = wrapper
      .findAll('button')
      .find(button => button.text() === name);
    await target.trigger('click');
    await flushPromises();
  };
  beforeEach(async () => {
    configurationRequest.mockResolvedValueOnce({ items: [row] });
    wrapper = mount(SealedVault, { props: { accountId: 41 } });
    await flushPromises();
  });
  afterEach(() => {
    wrapper.unmount();
    vi.resetAllMocks();
  });
  it('requires explicit confirmation and the displayed version before erasing', async () => {
    await click('SEALED_VAULT.ERASE');
    expect(configurationRequest).toHaveBeenCalledTimes(1);
    await click('SEALED_VAULT.CANCEL');
    await click('SEALED_VAULT.ERASE');
    configurationRequest
      .mockResolvedValueOnce(null)
      .mockResolvedValueOnce({ items: [] });
    await click('SEALED_VAULT.CONFIRM');
    expect(configurationRequest).toHaveBeenNthCalledWith(
      2,
      expect.objectContaining({
        accountId: 41,
        method: 'DELETE',
        path: 'e2ee-vault/secrets/sealed',
        body: { schema_version: 1, expected_version: 4 },
      })
    );
    expect(wrapper.find('article').exists()).toBe(false);
  });
  it('clears metadata on revoked access', async () => {
    configurationRequest.mockRejectedValueOnce({ status: 403 });
    await click('SEALED_VAULT.EXPORT');
    expect(wrapper.get('[role=alert]').text()).toBe('SEALED_VAULT.DENIED');
    expect(wrapper.find('article').exists()).toBe(false);
  });
  it('submits only the selected package with the displayed rotation version', async () => {
    const data = { ciphertext: 'A'.repeat(44), attestation: 'a.b.c' };
    const picker = wrapper.get('input');
    Object.defineProperty(picker.element, 'files', {
      value: [{ size: 100, text: async () => JSON.stringify(data) }],
    });
    await picker.trigger('change');
    configurationRequest.mockRejectedValueOnce({ status: 409 });
    await click('SEALED_VAULT.ROTATE');
    expect(configurationRequest).toHaveBeenLastCalledWith(
      expect.objectContaining({
        method: 'PATCH',
        body: { ...data, schema_version: 1, expected_version: 4 },
      })
    );
    expect(wrapper.get('[role=alert]').text()).toBe('SEALED_VAULT.CONFLICT');
  });
});
