<script setup>
import { messageCount } from './regionalMessages';
import { ref, watch, onBeforeUnmount } from 'vue';
import { useI18n } from 'vue-i18n';
import { configurationRequest } from './configuration';

const props = defineProps({
  accountId: { type: [String, Number], required: true },
  thread: { type: [Number, String], required: true },
  revision: { type: [String, Number], default: 0 },
});
const emit = defineEmits(['close']);
const { t } = useI18n();
const profiles = ref([]);
const choice = ref('');
const result = ref(null);
const error = ref('');
const loading = ref(false);
const path = 'i18n-compliance/bundles';
let controller;

async function load(list = false, save = false) {
  controller?.abort();
  const active = new AbortController();
  controller = active;
  const accountId = props.accountId;
  const signal = active.signal;
  loading.value = true;
  result.value = null;
  error.value = '';
  try {
    if (list) {
      profiles.value = [];
      choice.value = '';
      const data = await configurationRequest({ accountId, path, signal });
      if (signal.aborted) return;
      profiles.value = data.items.filter(row => row.consent);
      choice.value = profiles.value[0]?.id || '';
    }
    const row = profiles.value.find(item => item.id === choice.value);
    if (!row) return;
    const body = {
      schema_version: 1,
      expected_version: row.version,
      conversation_id: Number(props.thread),
    };
    const data = await configurationRequest({
      accountId,
      path: path + '/' + row.id + '/export_thread',
      signal,
      method: 'POST',
      body,
    });
    if (
      signal.aborted ||
      data.conversation_id !== body.conversation_id ||
      data.locale !== row.locale
    )
      return;
    result.value = data;
    if (save) {
      const href = URL.createObjectURL(
        new Blob([JSON.stringify(data)], { type: 'application/json' })
      );
      const link = document.createElement('a');
      link.href = href;
      link.download = 'redacted-conversation.json';
      link.click();
      URL.revokeObjectURL(href);
    }
  } catch (e) {
    if (!signal.aborted) error.value = t('PANEL_F33.DENIED');
  } finally {
    if (!signal.aborted) loading.value = false;
  }
}
function count(data) {
  return messageCount(data.locale, data.entries.length);
}
watch(
  () => [props.accountId, props.thread],
  () => load(true),
  { immediate: true }
);
watch(
  () => props.revision,
  () => {
    if (choice.value) load();
  }
);
onBeforeUnmount(() => controller?.abort());
</script>

<template>
  <section
    class="flex flex-col gap-2 p-4 overflow-auto"
    :lang="result?.locale"
    :dir="result?.direction"
    :aria-busy="loading"
  >
    <div class="flex flex-wrap items-center gap-2">
      <button type="button" @click="emit('close')">
        {{ t('PANEL_F33.BACK') }}
      </button>
      <select
        v-model="choice"
        :aria-label="t('PANEL_F33.LOCALE')"
        @change="load()"
      >
        <option
          v-for="profile in profiles"
          :key="profile.id"
          :value="profile.id"
        >
          {{ profile.locale }}
        </option>
      </select>
      <button type="button" @click="load(true)">
        {{ t('PANEL_F33.RELOAD') }}
      </button>
    </div>
    <p v-if="loading" role="status">{{ t('PANEL_F33.WORKING') }}</p>
    <p v-else-if="error" role="alert">{{ error }}</p>
    <p v-else-if="!result">{{ t('PANEL_F33.NO_PROFILE') }}</p>
    <template v-else>
      <h3>
        {{ result.labels.subject }} <bdi>{{ result.conversation_id }}</bdi>
      </h3>
      <p>{{ result.labels.thread }} {{ count(result) }}</p>
      <ol>
        <li v-for="(entry, index) in result.entries" :key="index">
          <bdi>{{ entry }}</bdi>
        </li>
      </ol>
      <button type="button" @click="load(false, true)">
        {{ t('PANEL_F33.DOWNLOAD') }}
      </button>
    </template>
  </section>
</template>
