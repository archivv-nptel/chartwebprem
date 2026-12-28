import { flushPromises, mount } from '@vue/test-utils';
import messages from 'widget/i18n/locale/en.json';
import SurveyInvitation from 'widget/components/SurveyInvitation.vue';
import { API } from 'widget/helpers/axios';

vi.mock('widget/helpers/axios', () => ({
  API: { get: vi.fn(), post: vi.fn() },
}));
describe('visitor survey consent', () => {
  let view;
  beforeEach(async () => {
    API.get.mockResolvedValue({
      data: { status: 'available', conversation_id: 31 },
    });
    const translate = (key, args = {}) =>
      messages.RESOLUTION_SURVEY[key.split('.')[1]].replace(
        '{status}',
        args.status
      );
    view = mount(SurveyInvitation, { global: { mocks: { $t: translate } } });
    await flushPromises();
  });
  afterEach(() => {
    view.unmount();
    vi.clearAllMocks();
  });
  it('requires a choice, pins the ticket and reuses the chosen type on withdrawal', async () => {
    expect(API.post).not.toHaveBeenCalled();
    await view.get('select').setValue('nps');
    API.post.mockResolvedValueOnce({
      data: { status: 'consented', survey_type: 'nps' },
    });
    await view.get('button').trigger('click');
    await flushPromises();
    expect(API.post.mock.calls[0][1]).toEqual({
      schema_version: 1,
      conversation_id: 31,
      survey_type: 'nps',
      accepted: true,
    });
    expect(view.text()).toContain('Withdraw consent');
    API.post.mockResolvedValueOnce({ data: { status: 'withdrawn' } });
    await view.get('button').trigger('click');
    await flushPromises();
    expect(API.post.mock.calls[1][1]).toMatchObject({
      accepted: false,
      survey_type: 'nps',
    });
    expect(view.find('button').exists()).toBe(false);
  });
  it('refreshes after ambiguous delivery and never automatically resends', async () => {
    API.post.mockRejectedValueOnce({ response: { status: 409 } });
    await view.get('button').trigger('click');
    await flushPromises();
    expect(view.get('[role="alert"]').text()).toContain('Refresh');
    API.get.mockResolvedValueOnce({ data: { status: 'delivered' } });
    await view.get('button').trigger('click');
    await flushPromises();
    expect(API.post).toHaveBeenCalledTimes(1);
    expect(view.text()).toContain('delivered');
  });
});
