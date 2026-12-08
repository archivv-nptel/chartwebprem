import wootAPI from '../apiClient';
import { getTestimonialContent } from '../testimonials';

vi.mock('../apiClient', () => ({ default: { get: vi.fn() } }));

describe('standalone testimonials', () => {
  it('returns no testimonials without making a network request', async () => {
    await expect(getTestimonialContent()).resolves.toEqual({ data: [] });
    expect(wootAPI.get).not.toHaveBeenCalled();
  });
});
