<script setup>
import { ref } from 'vue';
import { decodeTree, encodeTree } from './treeForm';

const props = defineProps({ modelValue: { type: String, required: true } });
const emit = defineEmits(['update:modelValue', 'editing']);
const form = ref(null);
const failed = ref(false);
function edit() {
  failed.value = false;
  try {
    form.value = decodeTree(props.modelValue);
    emit('editing', true);
  } catch {
    failed.value = true;
  }
}
function cancel() {
  failed.value = false;
  form.value = null;
  emit('editing', false);
}
function append() {
  let count = 1;
  const existing = new Set(form.value.nodes.map(node => node.id));
  while (existing.has('step' + count)) count += 1;
  form.value.nodes.push({
    id: 'step' + count,
    kind: 'agent',
    text: '',
    edges: [],
  });
}
function apply() {
  try {
    emit('update:modelValue', JSON.stringify(encodeTree(form.value), null, 2));
    cancel();
  } catch {
    failed.value = true;
  }
}
</script>

<template>
  <div class="flex flex-col gap-3">
    <button
      v-if="!form"
      type="button"
      class="underline text-n-blue-11"
      @click="edit"
    >
      {{ $t('CW_CONFIG.TREE_EDIT') }}
    </button>
    <template v-else>
      <label>
        {{ $t('CW_CONFIG.TREE_START') }}
        <select v-model="form.start">
          <option v-for="step in form.nodes" :key="step.id" :value="step.id">
            {{ step.id }}
          </option>
        </select>
      </label>
      <fieldset
        v-for="(node, index) in form.nodes"
        :key="node.id"
        class="flex flex-col gap-2 p-3 border rounded-lg border-n-weak"
      >
        <legend>{{ node.id }}</legend>
        <label>
          {{ $t('CW_CONFIG.TREE_TEXT') }}
          <input v-model="node.text" maxlength="500" type="text" />
        </label>
        <label>
          {{ $t('CW_CONFIG.TREE_KIND') }}
          <select v-model="node.kind">
            <option value="question">
              {{ $t('CW_CONFIG.TREE_QUESTION') }}
            </option>
            <option value="solved">{{ $t('CW_CONFIG.TREE_SOLVED') }}</option>
            <option value="agent">{{ $t('CW_CONFIG.TREE_AGENT') }}</option>
          </select>
        </label>
        <template v-if="node.kind === 'question'">
          <div
            v-for="(edge, i) in node.edges"
            :key="i"
            class="flex flex-wrap items-center gap-2"
          >
            <label>
              {{ $t('CW_CONFIG.TREE_LABEL') }}
              <input v-model="edge.label" maxlength="80" type="text" />
            </label>
            <label>
              {{ $t('CW_CONFIG.TREE_TARGET') }}
              <select v-model="edge.target">
                <option
                  v-for="dest in form.nodes"
                  :key="dest.id"
                  :value="dest.id"
                  :disabled="dest.id === node.id"
                >
                  {{ dest.id }}
                </option>
              </select>
            </label>
            <button
              type="button"
              class="underline"
              @click="node.edges.splice(i, 1)"
            >
              {{ $t('CW_CONFIG.TREE_CUT') }}
            </button>
          </div>
          <button
            type="button"
            class="underline"
            :disabled="node.edges.length >= 8"
            @click="node.edges.push({ label: '', target: '' })"
          >
            {{ $t('CW_CONFIG.TREE_CHOICE') }}
          </button>
        </template>
        <button
          type="button"
          class="underline"
          :disabled="node.id === form.start"
          @click="form.nodes.splice(index, 1)"
        >
          {{ $t('CW_CONFIG.TREE_DELETE') }}
        </button>
      </fieldset>
      <button
        type="button"
        class="underline"
        :disabled="form.nodes.length >= 64"
        @click="append"
      >
        {{ $t('CW_CONFIG.TREE_ADD') }}
      </button>
      <label>
        <input v-model="form.publish" type="checkbox" />
        {{ $t('CW_CONFIG.TREE_PUBLISH') }}
      </label>
      <div class="flex gap-3">
        <button type="button" class="underline" @click="apply">
          {{ $t('CW_CONFIG.TREE_APPLY') }}
        </button>
        <button type="button" class="underline" @click="cancel">
          {{ $t('CW_CONFIG.CANCEL') }}
        </button>
      </div>
    </template>
    <p v-if="failed" role="alert">{{ $t('CW_CONFIG.TREE_INVALID') }}</p>
  </div>
</template>
