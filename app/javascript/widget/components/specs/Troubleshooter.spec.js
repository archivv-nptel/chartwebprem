import { flushPromises, mount } from '@vue/test-utils';
import { takeDraft } from '../treeProgress';
import Troubleshooter from '../Troubleshooter.vue';
const steps = {
  a: { text: '<img src=x>', choices: { Yes: 'b', No: 'c' } },
  b: { text: 'Great', outcome: 'solved' },
  c: { text: 'Chat', outcome: 'agent' },
};
describe('Troubleshooter', () => {
  const send = vi.fn();
  let wrapper;
  beforeEach(() => {
    vi.stubGlobal('fetch', send);
    vi.stubGlobal('chatwootWebChannel', { websiteToken: 'abc' });
  });
  afterEach(() => {
    wrapper.unmount();
    sessionStorage.clear();
    vi.unstubAllGlobals();
    vi.resetAllMocks();
  });
  it('navigates locally and requests one conversation without submitting answers', async () => {
    send.mockResolvedValueOnce({
      ok: true,
      status: 200,
      json: async () => ({ steps, start: 'a' }),
    });
    wrapper = mount(Troubleshooter);
    await flushPromises();
    expect(wrapper.find('img').exists()).toBe(false);
    expect(send.mock.calls[0][1].credentials).toBe('omit');
    await wrapper.findAll('button')[0].trigger('click');
    expect(wrapper.text()).toContain('Great');
    await wrapper.findAll('button')[0].trigger('click');
    await wrapper.findAll('button')[1].trigger('click');
    expect(wrapper.text()).toContain('Chat');
    await wrapper.findAll('button')[0].trigger('click');
    await wrapper.findAll('button')[0].trigger('click');
    expect(wrapper.emitted('handoff')).toEqual([[]]);
    expect(send).toHaveBeenCalledTimes(1);
  });
  it('only prepares an editable local draft with explicit consent', async () => {
    send.mockResolvedValueOnce({
      ok: true,
      status: 200,
      json: async () => ({ steps, start: 'a', version: 1 }),
    });
    wrapper = mount(Troubleshooter);
    await flushPromises();
    expect(sessionStorage.getItem('cw.troubleshoot.abc')).toBeNull();
    await wrapper.findAll('button')[1].trigger('click');
    await wrapper.findAll('input')[0].setValue(true);
    await wrapper.findAll('button')[0].trigger('click');
    expect(takeDraft('abc')).toBe('<img src=x> → Chat');
    expect(takeDraft('abc')).toBe('');
    expect(send).toHaveBeenCalledTimes(1);
  });
  it('keeps the existing home screen when no tree is published', async () => {
    send.mockResolvedValueOnce({ status: 204 });
    wrapper = mount(Troubleshooter);
    await flushPromises();
    expect(wrapper.find('button').exists()).toBe(false);
  });
  it('reports a failure and offers an explicit retry', async () => {
    send
      .mockRejectedValueOnce(new Error('unavailable'))
      .mockResolvedValueOnce({ status: 204 });
    wrapper = mount(Troubleshooter);
    await flushPromises();
    expect(wrapper.find('[role=alert]').exists()).toBe(true);
    await wrapper.get('button').trigger('click');
    await flushPromises();
    expect(wrapper.find('[role=alert]').exists()).toBe(false);
  });
});
