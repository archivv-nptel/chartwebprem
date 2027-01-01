import { mount, flushPromises } from '@vue/test-utils';
import { configurationRequest } from '../configuration';
import Panel from '../operations/R21-F25.vue';
vi.mock('../configuration', () => ({ configurationRequest: vi.fn() }));

describe('Feature rollouts', () => {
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
    expect(panel.get('[role="alert"]').text()).toBe('ROLLOUTS.DENIED');
    expect(panel.find('article').exists()).toBe(false);
    configurationRequest.mockRejectedValueOnce({ status: 503 });
    await click();
    expect(panel.get('[role="alert"]').text()).toBe('ROLLOUTS.UNAVAILABLE');
  });
  it('refuses malformed JSON and retains the request key when a valid submission is retried', async () => {
    await open({ items: [] });
    await panel.get('textarea').setValue('invalid');
    await click(1);
    expect(configurationRequest).toHaveBeenCalledTimes(1);
    await panel.get('textarea').setValue('{"flag":"test"}');
    configurationRequest
      .mockRejectedValueOnce({ status: 503 })
      .mockRejectedValueOnce({ status: 409 });
    await click(1);
    await click(1);
    expect(configurationRequest.mock.calls[1][0].key).toBe(
      configurationRequest.mock.calls[2][0].key
    );
    expect(panel.get('[role="alert"]').text()).toBe('ROLLOUTS.CONFLICT');
  });
  it('fences a disable with the row version and refreshes the decision', async () => {
    const item = {
      id: 'one',
      version: 8,
      payload: { flag: 'trial', basis_points: 10 },
      decision: { variant: 'a' },
    };
    await open({ items: [item] });
    configurationRequest
      .mockResolvedValueOnce({})
      .mockResolvedValueOnce({ items: [{ ...item, status: 'disabled' }] });
    await click(2);
    expect(configurationRequest.mock.calls[1][0].body.expected_version).toBe(8);
    expect(panel.text()).toContain('ROLLOUTS.DISABLED');
  });
});
