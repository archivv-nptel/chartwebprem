import { flushPromises, mount } from '@vue/test-utils';
import LiveSession from 'shared/components/LiveSession.vue';

describe('live support consent', () => {
  let wrapper;
  const send = vi.fn();
  const show = (host = false) => {
    wrapper = mount(LiveSession, { props: { host, send } });
  };
  const state = (phase, version = 1) => ({
    id: 'live',
    phase,
    version,
    mode: 'voice_and_screen',
    expires_at: Math.floor(Date.now() / 1000) + 5,
  });
  const click = async name => {
    await wrapper
      .findAll('button')
      .find(item => item.text().endsWith(name))
      .trigger('click');
    await flushPromises();
  };
  afterEach(() => {
    wrapper.unmount();
    vi.useRealTimers();
    send.mockReset();
  });
  it('sends the exact requested mode to the visitor and waits for the provider', async () => {
    send
      .mockResolvedValueOnce(state('awaiting_consent'))
      .mockResolvedValueOnce(state('authorized', 2))
      .mockResolvedValueOnce(state('ready', 3));
    show();
    await click('CHECK');
    expect(wrapper.text()).toContain('BOTH');
    expect(wrapper.text()).not.toContain('JOIN');
    await click('ALLOW');
    expect(send.mock.calls[1][0]).toBe('accept');
    expect(send.mock.calls[1][1]).toMatchObject({
      mode: 'voice_and_screen',
      version: 1,
    });
    expect(wrapper.text()).not.toContain('JOIN');
    await click('REFRESH');
    expect(wrapper.text()).toContain('JOIN');
  });
  it('removes entry on expiry and rejects a stale change', async () => {
    vi.useFakeTimers({ toFake: ['Date', 'setTimeout', 'clearTimeout'] });
    send
      .mockResolvedValueOnce(state('ready'))
      .mockRejectedValueOnce({ status: 409 });
    show();
    await click('CHECK');
    expect(wrapper.text()).toContain('JOIN');
    await vi.advanceTimersByTimeAsync(6000);
    expect(wrapper.text()).not.toContain('JOIN');
    await click('REFRESH');
    expect(wrapper.get('[role="alert"]').text()).toContain('CONFLICT');
  });
  it('retains the original retry key for a lost response and never lets hosts consent', async () => {
    send
      .mockRejectedValueOnce(new Error('offline'))
      .mockResolvedValueOnce(state('awaiting_consent'));
    show(true);
    await wrapper.get('select').setValue('voice_and_screen');
    await click('START');
    expect(wrapper.get('[role="alert"]').text()).toContain('ERROR');
    await click('START');
    expect(send.mock.calls[0][3]).toBeTruthy();
    expect(send.mock.calls[1][3]).toBe(send.mock.calls[0][3]);
    expect(wrapper.text()).not.toContain('ALLOW');
    expect(wrapper.text()).toContain('STOP');
  });
});
