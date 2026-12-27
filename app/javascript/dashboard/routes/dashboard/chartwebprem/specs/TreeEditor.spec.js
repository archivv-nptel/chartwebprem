import { mount } from '@vue/test-utils';
import TreeEditor from '../TreeEditor.vue';
import { decodeTree, encodeTree } from '../treeForm';

const sample = {
  publish: false,
  start: 'first',
  steps: {
    first: { text: 'Ready?', choices: { Yes: 'done', No: 'help' } },
    done: { text: 'Resolved', outcome: 'solved' },
    help: { text: 'Ask', outcome: 'agent' },
  },
};
describe('Decision tree form', () => {
  it('preserves a published graph when loaded for editing', () => {
    expect(encodeTree(decodeTree(JSON.stringify(sample)))).toEqual(sample);
  });
  it('requires reachable, finite paths with unique labels and bounded UTF-8 text', () => {
    ['first', 'done', 'missing'].forEach(target => {
      const form = decodeTree(JSON.stringify(sample));
      form.nodes[0].edges[1].target = target;
      expect(() => encodeTree(form)).toThrow();
    });
    const form = decodeTree(JSON.stringify(sample));
    form.nodes[0].edges[1].label = 'Yes';
    expect(() => encodeTree(form)).toThrow();
    form.nodes[0].edges[1].label = '界'.repeat(27);
    expect(() => encodeTree(form)).toThrow();
    expect(() =>
      decodeTree(JSON.stringify({ ...sample, unknown: true }))
    ).toThrow();
  });
  it('requires applying edits explicitly and leaves the raw JSON alone on a failed edit', async () => {
    const wrapper = mount(TreeEditor, {
      props: { modelValue: JSON.stringify(sample) },
    });
    const press = name =>
      wrapper
        .findAll('button')
        .find(el => el.text() === 'CW_CONFIG.' + name)
        .trigger('click');
    await press('TREE_EDIT');
    await wrapper.get('input[type="text"]').setValue('');
    await press('TREE_APPLY');
    expect(wrapper.get('[role="alert"]').exists()).toBe(true);
    expect(wrapper.emitted('update:modelValue')).toBeUndefined();
    await wrapper.get('input[type="text"]').setValue('Reset?');
    await press('TREE_APPLY');
    expect(
      JSON.parse(wrapper.emitted('update:modelValue')[0][0]).steps.first.text
    ).toBe('Reset?');
    expect(wrapper.emitted('editing')).toEqual([[true], [false]]);
  });
});
