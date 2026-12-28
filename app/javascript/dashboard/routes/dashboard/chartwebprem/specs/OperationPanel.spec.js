import { flushPromises, mount } from '@vue/test-utils';
import { webcrypto } from 'node:crypto';
import OperationPanel from '../OperationPanel.vue';
import { configurationRequest } from '../configuration';

vi.mock('../configuration', () => ({ configurationRequest: vi.fn() }));

const definitions = import.meta.glob('../operations/*.js', {
  eager: true,
  import: 'default',
});

describe.each(Object.entries(definitions))(
  '%s dashboard operations',
  (key, definition) => {
    let wrapper;
    const feature = { path: key.split('/').pop().replace('.js', '') };
    const row = {
      id: 'one',
      version: 3,
      payload: Object.fromEntries(
        definition.fields.map(field => [field.name, field.initial ?? 'Welcome'])
      ),
    };
    const list = { [definition.collection]: [row] };

    beforeEach(async () => {
      vi.stubGlobal('crypto', webcrypto);
      configurationRequest.mockReset().mockResolvedValue(list);
      wrapper = mount(OperationPanel, {
        props: { accountId: 5, definition, feature },
      });
      await flushPromises();
    });

    afterEach(() => {
      wrapper.unmount();
      vi.unstubAllGlobals();
    });

    it('uses the active account, exact endpoint and latest displayed version', async () => {
      const path = [feature.path, definition.collection].join('/');
      expect(configurationRequest).toHaveBeenCalledWith(
        expect.objectContaining({ accountId: 5, path })
      );
      await wrapper.get('li button').trigger('click');
      await wrapper.get('form').trigger('submit');
      await vi.waitFor(() =>
        expect(configurationRequest).toHaveBeenCalledTimes(3)
      );
      const patch = configurationRequest.mock.calls[1][0];
      expect(patch).toMatchObject({
        path: path + '/one',
        method: 'PATCH',
        body: { expected_version: 3, schema_version: 1 },
      });
      if (definition.prepare) {
        expect(patch.body.expected_sha256).toMatch(/^[a-f0-9]{64}$/);
        expect(patch.body.channel).toBeUndefined();
      }
    });

    it('uses one retry key for an uncertain submission and clears records on revocation', async () => {
      const form = wrapper.get('form');
      const inputs = form.findAll('textarea, input[type=text]');
      await Promise.all(inputs.map(input => input.setValue('New request')));
      configurationRequest.mockRejectedValueOnce(new Error('network'));
      await form.trigger('submit');
      await vi.waitFor(() =>
        expect(wrapper.find('[role=alert]').exists()).toBe(true)
      );
      configurationRequest.mockRejectedValueOnce(
        Object.assign(new Error('denied'), { status: 403 })
      );
      await form.trigger('submit');
      await vi.waitFor(() =>
        expect(configurationRequest).toHaveBeenCalledTimes(3)
      );
      const [, [first], [second]] = configurationRequest.mock.calls;
      expect(first.key).toBeTruthy();
      expect(second.key).toBe(first.key);
      await flushPromises();
      expect(wrapper.find('li').exists()).toBe(false);
    });

    it('requires confirmation before a versioned delete', async () => {
      await wrapper.findAll('li button')[1].trigger('click');
      expect(configurationRequest).toHaveBeenCalledTimes(1);
      await wrapper.findAll('li button')[1].trigger('click');
      expect(configurationRequest.mock.calls[1][0]).toMatchObject({
        method: 'DELETE',
        body: { schema_version: 1, expected_version: 3 },
      });
    });
  }
);
