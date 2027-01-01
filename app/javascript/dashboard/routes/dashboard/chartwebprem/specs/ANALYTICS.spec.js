import { mount, flushPromises } from '@vue/test-utils';
import { configurationRequest } from '../configuration';
import Panel from '../operations/R21-F23.vue';
vi.mock('../configuration', () => ({ configurationRequest: vi.fn() }));

describe('Conversation reports', () => {
  let panel;
  async function open(board) {
    configurationRequest.mockResolvedValueOnce(board);
    panel = mount(Panel, { props: { accountId: 18 } });
    await flushPromises();
  }
  async function click(index = 0) {
    await panel.findAll('button')[index].trigger('click');
    await flushPromises();
  }
  beforeEach(() => {
    vi.stubGlobal('crypto', {
      randomUUID: vi.fn().mockReturnValue('test-key'),
    });
  });
  afterEach(() => {
    panel.unmount();
    vi.unstubAllGlobals();
    configurationRequest.mockReset();
  });
  it('clears account data and rejects a stale response after switching accounts', async () => {
    let finish;
    await open(
      new Promise(resolve => {
        finish = resolve;
      })
    );
    configurationRequest.mockRejectedValueOnce({ status: 403 });
    await panel.setProps({ accountId: 33 });
    finish({ items: [] });
    await flushPromises();
    expect(configurationRequest.mock.calls[0][0].signal.aborted).toBe(true);
    expect(panel.get('[role="alert"]').text()).toBe('ANALYTICS.DENIED');
    expect(panel.find('article').exists()).toBe(false);
    configurationRequest.mockRejectedValueOnce({ status: 503 });
    await click();
    expect(panel.get('[role="alert"]').text()).toBe('ANALYTICS.UNAVAILABLE');
  });
  const board = {
    items: [],
    snapshot: {
      proof: 'proof',
      digest: 'abc',
      report: { counts: { open: 3 } },
    },
  };
  it('rejects unsafe origins and never includes a bearer token in a URL', async () => {
    await open(board);
    configurationRequest.mockResolvedValueOnce({
      url: 'http://unsafe.test/',
      token: 'secret',
      expires_at: Date.now() / 1000 + 60,
    });
    await click(1);
    expect(panel.find('iframe').exists()).toBe(false);
    expect(panel.html()).not.toContain('secret');
  });
  it('destroys the embedded frame when the active account changes', async () => {
    await open(board);
    configurationRequest.mockResolvedValueOnce({
      url: 'https://widget.example.test/frame',
      token: 'secret',
      expires_at: Date.now() / 1000 + 60,
    });
    await click(1);
    expect(panel.get('iframe').attributes('src')).toBe(
      'https://widget.example.test/frame'
    );
    expect(panel.html()).not.toContain('secret');
    configurationRequest.mockRejectedValueOnce({ status: 403 });
    await panel.setProps({ accountId: 99 });
    expect(panel.find('iframe').exists()).toBe(false);
  });
  it('posts the cadence once and refreshes an empty schedule', async () => {
    await open(board);
    configurationRequest.mockResolvedValueOnce({}).mockResolvedValueOnce(board);
    await click(2);
    expect(configurationRequest.mock.calls[1][0].body).toEqual({
      schema_version: 1,
      cadence: 'weekly',
    });
    expect(panel.text()).toContain('ANALYTICS.EMPTY');
  });
});
