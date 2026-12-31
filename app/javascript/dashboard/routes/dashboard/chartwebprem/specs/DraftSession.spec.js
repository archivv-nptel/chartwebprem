import { createDraftSession } from '../draftSession';

function draft() {
  return createDraftSession(vi.fn(), vi.fn(), vi.fn());
}

describe('Yjs public reply draft', () => {
  it('merges independent offline edits in either order and ignores duplicate updates', () => {
    const first = draft();
    const second = draft();
    const observer = draft();
    try {
      first.edit('Hello');
      second.merge(first.delta(second.vector()));
      observer.merge(first.delta(observer.vector()));
      const base = observer.vector();
      first.edit('Hello team');
      second.edit('Hi! Hello');
      const left = first.delta(base);
      const right = second.delta(base);
      observer.merge(right);
      observer.merge(left);
      observer.merge(right);
      first.merge(right);
      second.merge(left);
      expect(observer.value()).toBe('Hi! Hello team');
      expect(first.value()).toBe(second.value());
      expect(first.value()).toBe(observer.value());
      expect(first.delta(second.vector())).toEqual(new Uint8Array([0, 0]));
    } finally {
      [first, second, observer].forEach(item => item.destroy());
    }
  });

  it('rejects credentials in a URL and refuses to reuse a destroyed document', () => {
    const session = draft();
    const grant = {
      contract: 'contracts.collab.yjs.ws.v1',
      url: 'wss://example.test/room?token=leak',
    };
    expect(() => session.connect(grant, vi.fn())).toThrow();
    session.destroy();
    expect(() =>
      session.connect({ ...grant, url: 'wss://example.test/other' }, vi.fn())
    ).toThrow();
  });
});
