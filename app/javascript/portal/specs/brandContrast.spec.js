import { contrast } from '../brandContrast';

describe('portal theme worker ABI', () => {
  it('produces contrasting ink at both extremes and across the threshold', () => {
    expect(contrast({ abi: 'v1', color: '#ffffff' })).toBe('#000000');
    expect(contrast({ abi: 'v2', color: '#000000' })).toBe('#ffffff');
    expect(contrast({ abi: 'v1', color: '#808080' })).toBe('#000000');
    expect(contrast({ abi: 'v2', color: '#7f7f7f' })).toBe('#ffffff');
  });
  it('refuses unknown versions and program text', () => {
    expect(() => contrast({ abi: 'v3', color: '#abcdef' })).toThrow();
    expect(() => contrast({ abi: 'v1', color: 'url(x)' })).toThrow();
  });
});
