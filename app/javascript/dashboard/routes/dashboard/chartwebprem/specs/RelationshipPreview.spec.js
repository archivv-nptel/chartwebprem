import { mount, flushPromises } from '@vue/test-utils';
import Preview from '../operations/R21-F09.vue';
import { configurationRequest } from '../configuration';

vi.mock('../configuration', () => ({ configurationRequest: vi.fn() }));
describe('relationship preview', () => {
  let view;
  beforeEach(async () => {
    configurationRequest.mockResolvedValueOnce({
      policies: [],
      enforced: false,
    });
    view = mount(Preview, { props: { accountId: 18 } });
    await flushPromises();
  });
  afterEach(() => {
    view.unmount();
    configurationRequest.mockReset();
  });
  it('keeps a positive preview separate from live access and clears it on edits', async () => {
    configurationRequest.mockResolvedValueOnce({
      allowed: true,
      preview: true,
    });
    await view.get('form button[type=button]').trigger('click');
    await flushPromises();
    expect(view.text()).toContain('R22_PREVIEW.MATCH');
    expect(view.text()).toContain('R22_PREVIEW.LOCAL');
    await view.get('input').setValue('user:2');
    expect(view.text()).not.toContain('R22_PREVIEW.MATCH');
  });
  it('removes the form on lost authorization', async () => {
    configurationRequest.mockRejectedValueOnce({ status: 403 });
    await view.get('form').trigger('submit');
    await flushPromises();
    expect(view.find('form').exists()).toBe(false);
    expect(view.get('[role=alert]').text()).toContain('R22_PREVIEW.DENIED');
  });
});
