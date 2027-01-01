// The wire format is mono 24 kHz, signed 16-bit PCM in network byte order.
// HTTP fragments may end in the middle of a sample or a JSON line.
export async function playVoice(body, context, signal) {
  const reader = body.getReader();
  const decoder = new TextDecoder();
  let buffered = '';
  let carry = '';
  let end = context.currentTime;
  let finished = false;
  let last;

  function schedule(encoded) {
    const bytes = carry + atob(encoded);
    const samples = Math.floor(bytes.length / 2);
    carry = bytes.slice(samples * 2);
    if (!samples) return;
    const buffer = context.createBuffer(1, samples, 24000);
    const channel = buffer.getChannelData(0);
    for (let i = 0; i < samples; i += 1) {
      const value = bytes.charCodeAt(i * 2) * 256 + bytes.charCodeAt(i * 2 + 1);
      channel[i] = (value >= 32768 ? value - 65536 : value) / 32768;
    }
    const source = context.createBufferSource();
    source.buffer = buffer;
    source.connect(context.destination);
    last = new Promise(resolve => {
      source.onended = resolve;
    });
    const when = Math.max(end, context.currentTime);
    source.start(when);
    end = when + buffer.duration;
  }

  let cancel;
  const interrupted = new Promise(resolve => {
    cancel = () => {
      reader.cancel().catch(() => {});
      resolve();
    };
  });
  signal.addEventListener('abort', cancel, { once: true });
  async function read() {
    if (signal.aborted) return;
    const { done, value } = await reader.read();
    if (signal.aborted || done) return;
    buffered += decoder.decode(value, { stream: true });
    const rows = buffered.split('\n');
    buffered = rows.pop();
    rows.forEach(row => {
      const frame = JSON.parse(row);
      if (finished || frame.error) throw new Error('Voice stream rejected');
      if (frame.done === true) finished = true;
      else schedule(frame.pcm);
    });
    await read();
  }
  try {
    await read();
    if (signal.aborted) return;
    if (!finished || carry || buffered || !last)
      throw new Error('Voice stream interrupted');
    await Promise.race([last, interrupted]);
  } finally {
    signal.removeEventListener('abort', cancel);
    reader.releaseLock();
  }
}
