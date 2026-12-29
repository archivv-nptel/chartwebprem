import { flushPromises, mount } from '@vue/test-utils';
import { configurationRequest } from '../configuration';
import EdgePerformance from '../operations/R21-F21.vue';

vi.mock('../configuration', () => ({ configurationRequest: vi.fn() }));

const article = {
  id: 10,
  title: 'Introduction',
  locale: 'en',
  version: 'rev1',
};
const board = () => ({ articles: [article], items: [] });
const result = {
  id: 'measured',
  created_at: '2026-12-01T01:00:00.000Z',
  payload: {
    article_id: 10,
    p95_baseline_us: 98,
    p95_cached_us: 74,
    reduction_pct: 24.49,
    met_target: false,
  },
};

describe('Edge performance', () => {
  let wrapper;
  async function open(value) {
    configurationRequest.mockResolvedValueOnce(value);
    wrapper = mount(EdgePerformance, { props: { accountId: 11 } });
    await flushPromises();
  }
  async function press(index = 0) {
    await wrapper.findAll('button')[index].trigger('click');
    await flushPromises();
  }
  beforeEach(() => {
    vi.stubGlobal('crypto', {
      randomUUID: vi
        .fn()
        .mockReturnValueOnce('request1')
        .mockReturnValueOnce('request2'),
    });
  });
  afterEach(() => {
    wrapper.unmount();
    vi.unstubAllGlobals();
    configurationRequest.mockReset();
  });

  it('reports a missed target and displays only one copy of a replayed benchmark', async () => {
    await open({ ...board(), items: [result] });
    configurationRequest.mockResolvedValueOnce({ ...result, replayed: true });
    await press(1);
    expect(wrapper.findAll('article')).toHaveLength(1);
    expect(wrapper.text()).toContain('EDGE_PERF.MISSED');
    expect(configurationRequest.mock.calls[1][0]).toMatchObject({
      accountId: 11,
      body: { article_id: 10, version: 'rev1', schema_version: 1 },
      key: 'request1',
      method: 'POST',
    });
  });

  it('retains an uncertain request key until successful recovery but drops it on conflict', async () => {
    await open(board());
    configurationRequest.mockRejectedValueOnce({ status: 503 });
    await press(1);
    expect(wrapper.get('[role="alert"]').text()).toBe('EDGE_PERF.ERROR');
    configurationRequest
      .mockResolvedValueOnce(board())
      .mockRejectedValueOnce({ status: 409 });
    await press();
    await press(1);
    expect(configurationRequest.mock.calls[3][0].key).toBe('request1');
    expect(wrapper.get('[role="alert"]').text()).toBe('EDGE_PERF.CONFLICT');
    configurationRequest
      .mockResolvedValueOnce(board())
      .mockResolvedValueOnce(result);
    await press();
    await press(1);
    expect(configurationRequest.mock.calls[5][0].key).toBe('request2');
  });

  it('removes the prior tenant results on account switch and denies access after revocation', async () => {
    await open({ ...board(), items: [result] });
    configurationRequest.mockRejectedValueOnce({ status: 403 });
    await wrapper.setProps({ accountId: 42 });
    await flushPromises();
    expect(wrapper.get('[role="alert"]').text()).toBe('EDGE_PERF.DENIED');
    expect(wrapper.find('article').exists()).toBe(false);
    expect(wrapper.find('select').exists()).toBe(false);
  });

  it('does not allow measuring an empty or disabled portal', async () => {
    await open({ articles: [], items: [] });
    expect(wrapper.text()).toContain('EDGE_PERF.EMPTY');
    configurationRequest.mockResolvedValueOnce({ ...board(), disabled: true });
    await press();
    expect(wrapper.text()).toContain('EDGE_PERF.DISABLED');
    expect(wrapper.findAll('button')).toHaveLength(1);
  });
});
