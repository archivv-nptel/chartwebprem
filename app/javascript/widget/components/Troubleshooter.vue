<script setup>
import { computed, onMounted, onScopeDispose, ref } from 'vue';

import { prepareDraft, rememberPath, resumePath } from './treeProgress';
const emit = defineEmits(['handoff']);
const graph = ref(null);
const path = ref([]);
const token = window.chatwootWebChannel?.websiteToken;
const remember = ref(false);
const transfer = ref(false);
const storageError = ref(false);
const failed = ref(false);
const submitted = ref(false);
const prompt = ref(null);
const current = computed(() => graph.value?.steps[path.value.at(-1)]);
let controller;

async function load() {
  if (!token) return;
  failed.value = false;
  controller = new AbortController();
  try {
    const response = await fetch(
      '/widget/' + encodeURIComponent(token) + '/troubleshooter',
      {
        signal: controller.signal,
        cache: 'no-store',
        credentials: 'omit',
        redirect: 'error',
        headers: { Accept: 'application/json' },
      }
    );
    if (response.status === 204) return;
    if (!response.ok) throw new Error('Widget tree unavailable');
    const data = await response.json();
    if (!data.steps?.[data.start]) throw new Error('Invalid widget tree');
    graph.value = data;
    path.value = [data.start];
    try {
      const restored = resumePath(token, data);
      if (restored) {
        path.value = restored;
        remember.value = true;
      }
    } catch {
      storageError.value = true;
    }
  } catch (error) {
    if (error.name !== 'AbortError') failed.value = true;
  }
}
onMounted(load);
onScopeDispose(() => controller?.abort());

function storeProgress() {
  try {
    rememberPath(
      token,
      graph.value.version,
      remember.value ? path.value : null
    );
  } catch {
    remember.value = false;
    storageError.value = true;
  }
}
function navigate(next) {
  transfer.value = false;
  path.value = next;
  if (remember.value) storeProgress();
  prompt.value?.focus();
}
function handoff() {
  if (submitted.value) return;
  submitted.value = true;
  const draft = transfer.value
    ? path.value
        .map(id => graph.value.steps[id].text)
        .join(' → ')
        .slice(0, 1200)
    : '';
  prepareDraft(token, draft);
  if (remember.value) {
    remember.value = false;
    storeProgress();
  }
  emit('handoff');
}
</script>

<template>
  <div v-if="failed" role="alert" class="p-3">
    <p>{{ $t('COMPONENTS.TROUBLESHOOTER.ERROR') }}</p>
    <button type="button" class="underline" @click="load">
      {{ $t('COMPONENTS.TROUBLESHOOTER.RETRY') }}
    </button>
  </div>
  <section
    v-else-if="current"
    class="flex flex-col gap-2 rounded-xl bg-n-solid-1 p-4 text-n-slate-12 shadow-sm"
  >
    <h2 ref="prompt" role="status" tabindex="-1" class="font-semibold">
      {{ current.text }}
    </h2>
    <button
      v-for="(target, label) in current.choices"
      :key="label"
      class="p-2 rounded-lg border border-n-weak text-start"
      type="button"
      @click="navigate([...path, target])"
    >
      {{ label }}
    </button>
    <label v-if="current.outcome === 'agent'" class="text-sm">
      <input v-model="transfer" type="checkbox" />
      {{ $t('COMPONENTS.TROUBLESHOOTER.SHARE') }}
    </label>
    <button
      v-if="current.outcome === 'agent'"
      type="button"
      class="underline"
      :disabled="submitted"
      @click="handoff"
    >
      {{ $t('COMPONENTS.TROUBLESHOOTER.ASK') }}
    </button>
    <div v-if="path.length > 1" class="flex justify-between gap-3 text-sm">
      <button
        type="button"
        class="underline"
        @click="navigate(path.slice(0, -1))"
      >
        {{ $t('COMPONENTS.TROUBLESHOOTER.BACK') }}
      </button>
      <button type="button" class="underline" @click="navigate([graph.start])">
        {{ $t('COMPONENTS.TROUBLESHOOTER.RESTART') }}
      </button>
    </div>
    <p v-if="storageError" role="status">
      {{ $t('COMPONENTS.TROUBLESHOOTER.STORAGE') }}
    </p>
    <label v-else class="text-sm">
      <input v-model="remember" type="checkbox" @change="storeProgress" />
      {{ $t('COMPONENTS.TROUBLESHOOTER.REMEMBER') }}
    </label>
  </section>
</template>
