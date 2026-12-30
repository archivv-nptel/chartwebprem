import { flushPromises, mount } from '@vue/test-utils';
import { configurationRequest } from '../configuration';
import StorageArchive from '../operations/R21-F17.vue';

vi.mock('../configuration', () => ({ configurationRequest: vi.fn() }));
const row = {
  id: 'capture',
  version: 4,
  payload: { count: 1, retain_until: 1, object_sha256: 'abc' },
};

describe('Category backups', () => {
  let wrapper;
  const button = name =>
    wrapper
      .findAll('button')
      .find(item => item.text() === 'STORAGE_ARCHIVE.' + name);
  const click = async name => {
    await button(name).trigger('click');
    await flushPromises();
  };
  beforeEach(async () => {
    configurationRequest.mockResolvedValueOnce({ items: [row] });
    wrapper = mount(StorageArchive, { props: { accountId: 12 } });
    await flushPromises();
  });
  afterEach(() => {
    wrapper.unmount();
    vi.resetAllMocks();
  });

  it('retains the idempotency key when a response is lost', async () => {
    configurationRequest.mockRejectedValueOnce(new Error('offline'));
    await wrapper.get('form').trigger('submit');
    await flushPromises();
    expect(wrapper.get('[role="alert"]').text()).toBe('STORAGE_ARCHIVE.DOWN');
    configurationRequest
      .mockResolvedValueOnce({})
      .mockResolvedValueOnce({ items: [row] });
    await wrapper.get('form').trigger('submit');
    await flushPromises();
    const first = configurationRequest.mock.calls[1][0];
    expect(first.key).toBeTruthy();
    expect(configurationRequest.mock.calls[2][0]).toMatchObject({
      method: 'POST',
      key: first.key,
      body: { schema_version: 1, retention_days: 30 },
    });
  });

  it('uses the displayed version and does not retry conflicts automatically', async () => {
    configurationRequest.mockRejectedValueOnce({ status: 409 });
    await click('RESTORE');
    expect(wrapper.get('[role="alert"]').text()).toBe(
      'STORAGE_ARCHIVE.CONFLICT'
    );
    expect(configurationRequest).toHaveBeenCalledTimes(2);
    expect(configurationRequest.mock.calls[1][0]).toMatchObject({
      accountId: 12,
      path: 'storage-partitions/snapshots/capture/restore',
      body: { schema_version: 1, expected_version: 4 },
    });
  });

  it('requires confirmation and clears the previous account on denial', async () => {
    await click('PURGE');
    await click('CANCEL');
    expect(configurationRequest).toHaveBeenCalledTimes(1);
    await click('PURGE');
    configurationRequest.mockRejectedValueOnce({ status: 403 });
    await click('CONFIRM');
    expect(configurationRequest.mock.calls[1][0]).toMatchObject({
      method: 'DELETE',
      body: { expected_version: 4 },
    });
    expect(wrapper.text()).not.toContain('abc');
    expect(wrapper.get('[role="alert"]').text()).toBe('STORAGE_ARCHIVE.DENIED');
  });
  it('does not display the last account after switching accounts', async () => {
    await click('PURGE');
    configurationRequest.mockResolvedValueOnce({ items: [] });
    await wrapper.setProps({ accountId: 13 });
    await flushPromises();
    expect(wrapper.text()).not.toContain('abc');
    expect(button('CONFIRM')).toBeUndefined();
    expect(configurationRequest.mock.calls[1][0].accountId).toBe(13);
  });
});
