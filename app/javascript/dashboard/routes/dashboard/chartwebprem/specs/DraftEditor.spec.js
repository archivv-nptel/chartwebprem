import { mount, flushPromises } from '@vue/test-utils';
import { configurationRequest } from '../configuration';
import Editor from '../operations/R21-F22.vue';

vi.mock('../configuration', () => ({ configurationRequest: vi.fn() }));

describe('Collaborative draft access', () => {
  it('does not transmit a message or expose a text editor when a conversation is forbidden', async () => {
    configurationRequest.mockRejectedValueOnce({ status: 403 });
    const panel = mount(Editor, {
      props: { conversationId: 12, accountId: 37 },
    });
    await panel.get('button').trigger('click');
    await flushPromises();
    expect(configurationRequest).toHaveBeenCalledWith(
      expect.objectContaining({
        path: 'crdt-collab/drafts/12/session',
        accountId: 37,
        method: 'POST',
        body: { schema_version: 1 },
      })
    );
    expect(panel.get('[role="status"]').text()).toBe('COEDIT.DENIED');
    expect(panel.find('textarea').exists()).toBe(false);
    expect(panel.emitted('useDraft')).toBeUndefined();
    await panel.setProps({ accountId: 84 });
    expect(panel.find('[role="status"]').exists()).toBe(false);
    panel.unmount();
  });
});
