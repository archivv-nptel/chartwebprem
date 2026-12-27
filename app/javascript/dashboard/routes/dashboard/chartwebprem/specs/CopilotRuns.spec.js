import { flushPromises, mount } from '@vue/test-utils';
import { ref } from 'vue';
import { useAccount } from 'dashboard/composables/useAccount';
import CopilotRuns from '../CopilotRuns.vue';
vi.mock('dashboard/composables/useAccount', () => ({ useAccount: vi.fn() }));
vi.mock('dashboard/api/auth', () => ({
  default: { getAuthData: () => ({ 'access-token': 'access' }) },
}));
const response = (status, http = 200) => ({
  ok: http < 400,
  status: http,
  json: async () => ({
    id: 23,
    conversation_id: 11,
    status,
    checkpoints: [{ id: 1, task: 'summarize', message: '<img src=x>' }],
  }),
});
describe('CopilotRuns', () => {
  let wrapper;
  let accountId;
  const send = vi.fn();
  async function start() {
    await wrapper.get('input').setValue('11');
    await wrapper.get('form').trigger('submit');
    await flushPromises();
  }
  beforeEach(() => {
    vi.useFakeTimers({ toFake: ['setTimeout', 'clearTimeout'] });
    vi.stubGlobal('fetch', send);
    accountId = ref(9);
    useAccount.mockReturnValue({ accountId });
    wrapper = mount(CopilotRuns);
  });
  afterEach(() => {
    wrapper.unmount();
    vi.useRealTimers();
    vi.unstubAllGlobals();
    vi.resetAllMocks();
  });
  it('polls a scoped run and renders provider text as plain text', async () => {
    send
      .mockResolvedValueOnce(response('queued'))
      .mockResolvedValueOnce(response('completed'));
    await start();
    const [url, options] = send.mock.calls[0];
    expect(url).toContain('copilot/runs?account_id=9');
    expect(options.headers['access-token']).toBe('access');
    expect(JSON.parse(options.body).tasks.reply_suggestion).toEqual([
      'summarize',
    ]);
    await vi.advanceTimersByTimeAsync(2000);
    expect(send.mock.calls[1][0]).toContain('copilot/runs/23?account_id=9');
    expect(wrapper.find('img').exists()).toBe(false);
    expect(wrapper.text()).toContain('<img src=x>');
    expect(wrapper.get('input').element.disabled).toBe(false);
  });
  it('retains the same key after a lost receipt', async () => {
    send
      .mockRejectedValueOnce(new Error('offline'))
      .mockResolvedValueOnce(response('degraded'));
    await start();
    await wrapper.findAll('button').at(-1).trigger('click');
    await flushPromises();
    const keys = send.mock.calls.map(([, o]) => o.headers['Idempotency-Key']);
    expect(keys[0]).toBeTruthy();
    expect(keys[1]).toBe(keys[0]);
    expect(wrapper.text()).toContain('CW_COPILOT.DEGRADED');
  });
  it('forgets the previous account during a late response', async () => {
    let resolve;
    send.mockReturnValueOnce(
      new Promise(r => {
        resolve = r;
      })
    );
    await start();
    accountId.value = 17;
    expect(send.mock.calls[0][1].signal.aborted).toBe(true);
    resolve(response('completed'));
    await flushPromises();
    expect(wrapper.find('article').exists()).toBe(false);
    expect(wrapper.get('input').element.value).toBe('');
  });
  it('clears partial output after revocation and stops polling', async () => {
    send
      .mockResolvedValueOnce(response('running'))
      .mockResolvedValueOnce(response('failed', 403));
    await start();
    await vi.advanceTimersByTimeAsync(6000);
    expect(send).toHaveBeenCalledTimes(2);
    expect(wrapper.find('article').exists()).toBe(false);
    expect(wrapper.text()).toContain('CW_COPILOT.DENIED');
  });
});
