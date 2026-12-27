import {
  prepareDraft,
  takeDraft,
  rememberPath,
  resumePath,
} from '../treeProgress';
describe('Private decision paths', () => {
  const graph = {
    version: 3,
    start: 'a',
    steps: { a: { choices: { Next: 'b' } }, b: { text: 'Private' } },
  };
  afterEach(() => {
    sessionStorage.clear();
    vi.useRealTimers();
  });
  it('scopes saved progress to this widget and this graph, without text', () => {
    rememberPath('alpha', 3, ['a', 'b']);
    expect(resumePath('alpha', graph)).toEqual(['a', 'b']);
    expect(resumePath('beta', graph)).toBeNull();
    expect(sessionStorage.getItem('cw.troubleshoot.alpha')).not.toContain(
      'Private'
    );
    expect(resumePath('alpha', { ...graph, version: 4 })).toBeNull();
    expect(sessionStorage.getItem('cw.troubleshoot.alpha')).toBeNull();
  });
  it('rejects disconnected paths and expires progress', () => {
    vi.useFakeTimers();
    rememberPath('x', 3, ['a', 'a']);
    expect(resumePath('x', graph)).toBeNull();
    rememberPath('x', 3, ['a', 'b']);
    vi.advanceTimersByTime(1800000);
    expect(resumePath('x', graph)).toBeNull();
  });
  it('consumes a draft once in the originating widget and discards it after two minutes', () => {
    vi.useFakeTimers();
    prepareDraft('a', 'Step');
    expect(takeDraft('b')).toBe('');
    prepareDraft('a', 'Step');
    expect(takeDraft('a')).toBe('Step');
    expect(takeDraft('a')).toBe('');
    prepareDraft('a', 'Step');
    vi.advanceTimersByTime(120000);
    expect(takeDraft('a')).toBe('');
  });
});
