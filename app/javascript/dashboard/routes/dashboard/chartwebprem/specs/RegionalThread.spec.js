import { flushPromises, mount } from '@vue/test-utils';
import { configurationRequest } from '../configuration';
import RegionalThread from '../RegionalThread.vue';
import { messageCount, messages } from '../regionalMessages';
import { gzipSync } from 'node:zlib';

vi.mock('../configuration', () => ({ configurationRequest: vi.fn() }));
describe('redacted active thread', () => {
  it('selects ICU forms and limits compressed locale sizes', () => {
    expect(messageCount('ar', 2)).toBe('رسالتان');
    expect(messageCount('en-US', 1)).toBe('1 message');
    Object.values(messages).forEach(forms =>
      expect(gzipSync(JSON.stringify(forms)).length).toBeLessThan(15360)
    );
  });
  it('switches direction without losing the selected thread and rechecks consent on export', async () => {
    const items = [
      { id: 'a', locale: 'ar', consent: true, version: 1 },
      { id: 'e', locale: 'en-US', consent: true, version: 2 },
    ];
    const data = {
      locale: 'ar',
      direction: 'rtl',
      conversation_id: 3,
      labels: { subject: 'Subject', thread: 'Thread' },
      entries: ['[email]'],
    };
    configurationRequest
      .mockResolvedValueOnce({ items })
      .mockResolvedValueOnce(data);
    const panel = mount(RegionalThread, { props: { accountId: 7, thread: 3 } });
    await flushPromises();
    expect(panel.attributes('dir')).toBe('rtl');
    configurationRequest.mockResolvedValueOnce({
      ...data,
      locale: 'en-US',
      direction: 'ltr',
    });
    await panel.get('select').setValue('e');
    await flushPromises();
    expect(panel.attributes('dir')).toBe('ltr');
    expect(panel.findAll('button').map(b => b.attributes('tabindex'))).toEqual([
      undefined,
      undefined,
      undefined,
    ]);
    configurationRequest.mockRejectedValueOnce({ status: 403 });
    await panel.findAll('button')[2].trigger('click');
    await flushPromises();
    expect(panel.find('ol').exists()).toBe(false);
    expect(panel.find('[role="alert"]').exists()).toBe(true);
    panel.unmount();
  });
});
