import { flushPromises, mount } from '@vue/test-utils';
import { configurationRequest } from '../configuration';
import VoiceSession from '../operations/R21-F29.vue';
import { playVoice } from '../voicePlayback';

vi.mock('../configuration', () => ({ configurationRequest: vi.fn() }));

const row = { id: 'session-1', version: 1, text: 'Welcome', locale: 'en-US' };

describe('Voice session boundaries', () => {
  let wrapper;
  async function open(items = []) {
    configurationRequest.mockResolvedValueOnce({ items });
    wrapper = mount(VoiceSession, { props: { accountId: 7 } });
    await flushPromises();
  }
  beforeEach(() => {
    vi.stubGlobal('crypto', { randomUUID: vi.fn(() => 'request-1') });
  });
  afterEach(() => {
    wrapper?.unmount();
    wrapper = undefined;
    configurationRequest.mockReset();
    vi.unstubAllGlobals();
  });

  it('reuses a lost create receipt without duplicating the text', async () => {
    await open();
    expect(wrapper.text()).toContain('VOICE_SESSION.EMPTY');
    await wrapper.get('textarea').setValue(row.text);
    configurationRequest.mockRejectedValueOnce({ status: 503 });
    await wrapper.get('form').trigger('submit');
    await flushPromises();
    expect(wrapper.get('[role="alert"]').text()).toContain('UNAVAILABLE');
    configurationRequest.mockResolvedValueOnce(row);
    await wrapper.get('form').trigger('submit');
    await flushPromises();
    expect(crypto.randomUUID).toHaveBeenCalledOnce();
    expect(wrapper.findAll('article')).toHaveLength(1);
    expect(wrapper.text()).toContain(row.text);
    expect(configurationRequest).toHaveBeenLastCalledWith(
      expect.objectContaining({
        accountId: 7,
        key: 'request-1',
        method: 'POST',
      })
    );
  });

  it('requires explicit confirmation and handles stale versions', async () => {
    await open([row]);
    await wrapper.findAll('article button')[1].trigger('click');
    expect(configurationRequest).toHaveBeenCalledOnce();
    configurationRequest.mockRejectedValueOnce({ status: 409 });
    await wrapper.get('[role="group"] button').trigger('click');
    await flushPromises();
    expect(configurationRequest).toHaveBeenLastCalledWith(
      expect.objectContaining({
        method: 'DELETE',
        body: { expected_version: 1, schema_version: 1 },
      })
    );
    expect(wrapper.text()).toContain('VOICE_SESSION.CONFLICT');
    expect(wrapper.find('[role="group"]').exists()).toBe(false);
  });

  it('clears private text on loss of access', async () => {
    await open([row]);
    configurationRequest.mockRejectedValueOnce({ status: 403 });
    await wrapper.get('section > button').trigger('click');
    await flushPromises();
    expect(wrapper.text()).not.toContain(row.text);
    expect(wrapper.text()).toContain('VOICE_SESSION.DENIED');
  });
});

function stream(parts) {
  const reader = {
    read: async () =>
      parts.length
        ? { value: new TextEncoder().encode(parts.shift()), done: false }
        : { done: true },
    cancel: vi.fn(async () => {}),
    releaseLock: vi.fn(),
  };
  return { getReader: () => reader };
}

describe('PCM playback', () => {
  it('reassembles samples split across HTTP and JSON frame boundaries', async () => {
    const samples = [];
    const channels = [];
    const context = {
      currentTime: 0,
      createBuffer: (count, size, rate) => {
        const channel = new Float32Array(size);
        channels.push(channel);
        return { duration: size / rate, getChannelData: () => channel };
      },
      createBufferSource: () => ({
        connect: vi.fn(),
        start(at) {
          samples.push(at);
          this.onended();
        },
      }),
    };
    const body = stream([
      '{"pc',
      'm":"gA=="}\n',
      '{"pcm":"AH//"}\n{"done":true}\n',
    ]);
    await playVoice(body, context, new AbortController().signal);
    expect(samples).toEqual([0]);
    expect(Array.from(channels[0])).toEqual([-1, 32767 / 32768]);
  });

  it('rejects missing completion instead of treating a cut stream as success', async () => {
    const body = stream(['{"pcm":"AQ=="}\n']);
    await expect(
      playVoice(body, {}, new AbortController().signal)
    ).rejects.toThrow('interrupted');
  });

  it('cancels an outstanding read when playback is interrupted', async () => {
    const controller = new AbortController();
    const body = stream([]);
    const work = playVoice(body, {}, controller.signal);
    controller.abort();
    await work;
    expect(body.getReader().cancel).toHaveBeenCalledOnce();
    expect(body.getReader().releaseLock).toHaveBeenCalledOnce();
  });
});
