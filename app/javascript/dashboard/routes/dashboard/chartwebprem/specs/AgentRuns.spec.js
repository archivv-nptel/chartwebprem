import { flushPromises, mount } from '@vue/test-utils';
import { configurationRequest } from '../configuration';
import Panel from '../operations/R21-F35.vue';
vi.mock('../configuration', () => ({ configurationRequest: vi.fn() }));
describe('supervised plan execution', () => {
  const row = {
    id: 'run',
    stage: 'planned',
    version: 1,
    goal: 'handoff',
    steps: ['inspect', 'private_note'],
    cursor: 0,
  };
  it('requires separate approval and preserves the checkpoint on unavailable tools', async () => {
    configurationRequest
      .mockResolvedValueOnce({ items: [row] })
      .mockResolvedValueOnce({ ...row, stage: 'approved', version: 2 })
      .mockRejectedValueOnce({ status: 503 });
    const panel = mount(Panel, { props: { accountId: 4 } });
    await flushPromises();
    await panel.get('article button').trigger('click');
    await flushPromises();
    expect(configurationRequest).toHaveBeenLastCalledWith(
      expect.objectContaining({
        method: 'PATCH',
        body: { schema_version: 1, operation: 'approve', expected_version: 1 },
      })
    );
    await panel.get('article button').trigger('click');
    await flushPromises();
    expect(configurationRequest).toHaveBeenLastCalledWith(
      expect.objectContaining({
        body: { schema_version: 1, operation: 'step', expected_version: 2 },
      })
    );
    expect(panel.find('[role="alert"]').exists()).toBe(true);
    expect(panel.get('progress').attributes('value')).toBe('0');
    panel.unmount();
  });
  it('hides records after switching accounts', async () => {
    configurationRequest
      .mockResolvedValueOnce({ items: [row] })
      .mockRejectedValueOnce({ status: 403 });
    const panel = mount(Panel, { props: { accountId: 4 } });
    await flushPromises();
    await panel.setProps({ accountId: 5 });
    await flushPromises();
    expect(panel.find('article').exists()).toBe(false);
    panel.unmount();
  });
});
