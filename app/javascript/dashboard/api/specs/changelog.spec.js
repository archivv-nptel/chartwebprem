import axios from 'axios';
import changelogAPI from '../changelog';

vi.mock('axios', () => ({ default: { get: vi.fn() } }));

describe('standalone changelog', () => {
  it('returns an empty feed without making a network request', async () => {
    await expect(changelogAPI.fetchFromHub()).resolves.toEqual({
      data: { posts: [] },
    });
    expect(axios.get).not.toHaveBeenCalled();
  });
});
