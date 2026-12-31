import { mount, flushPromises } from '@vue/test-utils';
import { configurationRequest } from '../configuration';
import Panel from '../operations/R21-F24.vue';
vi.mock('../configuration', () => ({ configurationRequest: vi.fn() }));

describe('Branded PDF reports', () => {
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
    expect(panel.get('[role="alert"]').text()).toBe('PDF_EXPORT.DENIED');
    expect(panel.find('article').exists()).toBe(false);
    configurationRequest.mockRejectedValueOnce({ status: 503 });
    await click();
    expect(panel.get('[role="alert"]').text()).toBe('PDF_EXPORT.UNAVAILABLE');
  });
  const board = { items: [], snapshot: { proof: 'signed', digest: 'abc' } };
  it('uses one delivery key across retries and submits only a colour and the signed snapshot', async () => {
    await open(board);
    configurationRequest
      .mockRejectedValueOnce({ status: 503 })
      .mockResolvedValueOnce({})
      .mockResolvedValueOnce(board);
    await click(1);
    await click(1);
    const [, first, second] = configurationRequest.mock.calls;
    expect(first[0].key).toBe(second[0].key);
    expect(second[0].body).toEqual({
      schema_version: 1,
      brand: '#1857b5',
      proof: 'signed',
    });
    expect(panel.text()).toContain('PDF_EXPORT.EMPTY');
  });
  it('never shows download actions on expired or queued exports', async () => {
    await open({
      ...board,
      items: [
        { id: 'a', payload: { phase: 'expired' } },
        { id: 'b', payload: { phase: 'queued' } },
      ],
    });
    expect(panel.text()).toContain('PDF_EXPORT.EXPIRED');
    expect(panel.text()).toContain('PDF_EXPORT.QUEUED');
    expect(panel.text()).not.toContain('PDF_EXPORT.DOWNLOAD');
  });
  it('rejects a non-PDF response without navigating', async () => {
    await open({ ...board, items: [{ id: 'c', payload: { phase: 'ready' } }] });
    configurationRequest.mockResolvedValueOnce(
      new Blob(['html'], { type: 'text/html' })
    );
    await click(2);
    expect(panel.get('[role="alert"]').text()).toBe('PDF_EXPORT.UNAVAILABLE');
  });
});
