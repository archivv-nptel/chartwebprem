<script setup>
import { ref, watch, onBeforeUnmount } from 'vue';
import { useI18n } from 'vue-i18n';
import { configurationRequest } from '../configuration';

const props = defineProps({
  accountId: { type: [Number, String], required: true },
});
const { t } = useI18n();
const path = 'i18n-compliance/bundles';
const form = ref({
  locale: 'ar',
  region: 'EU',
  consent: false,
  messages: { subject: 'موضوع', thread: 'محادثة' },
});
const rows = ref([]);
const busy = ref(false);
const error = ref('');
const conversation = ref('');
const selected = ref(null);
const output = ref(null);
const actor = ref(null);
let controller;
let submission;

function reset() {
  selected.value = null;
  output.value = null;
}

async function send(options = {}, apply = () => {}) {
  if (busy.value) return;
  const active = controller;
  busy.value = true;
  error.value = '';
  try {
    const data = await configurationRequest({
      accountId: props.accountId,
      path,
      signal: active.signal,
      ...options,
    });
    if (!active.signal.aborted) apply(data);
  } catch (e) {
    if (active.signal.aborted) return;
    reset();
    error.value = t('PANEL_F33.FAILED');
    if (e.status === 409) error.value = t('PANEL_F33.STALE');
    if ([401, 403, 404].includes(e.status)) {
      rows.value = [];
      actor.value = null;
      error.value = t('PANEL_F33.DENIED');
    }
  } finally {
    if (!active.signal.aborted) busy.value = false;
  }
}
function refresh() {
  reset();
  return send({}, data => {
    rows.value = data.items;
    actor.value = data.actor_id;
  });
}
function create() {
  const body = { schema_version: 1, ...form.value };
  const signature = JSON.stringify(body);
  if (submission?.signature !== signature)
    submission = { signature, key: crypto.randomUUID() };
  return send({ method: 'POST', body, key: submission.key }, row => {
    rows.value = [row, ...rows.value.filter(item => item.id !== row.id)];
    submission = null;
  });
}
function change(row, remove = false) {
  reset();
  const body = { schema_version: 1, expected_version: row.version };
  if (!remove) body.consent = !row.consent;
  return send(
    { path: path + '/' + row.id, method: remove ? 'DELETE' : 'PATCH', body },
    item => {
      rows.value = rows.value.filter(old => old.id !== row.id);
      if (item) rows.value.unshift(item);
    }
  );
}

function download(data) {
  const objectUrl = URL.createObjectURL(
    new Blob([JSON.stringify(data)], { type: 'application/json' })
  );
  const link = document.createElement('a');
  link.href = objectUrl;
  link.download = 'conversation.json';
  link.click();
  URL.revokeObjectURL(objectUrl);
}

function preview(row, save = false) {
  reset();
  const body = {
    schema_version: 1,
    expected_version: row.version,
    conversation_id: Number(conversation.value),
  };
  send(
    { path: path + '/' + row.id + '/export_thread', method: 'POST', body },
    data => {
      if (data.conversation_id !== Number(conversation.value)) return;
      if (save) download(data);
      selected.value = row.id;
      output.value = data;
    }
  );
}
watch(
  () => props.accountId,
  () => {
    controller?.abort();
    controller = new AbortController();
    busy.value = false;
    actor.value = null;
    rows.value = [];
    conversation.value = '';
    form.value = {
      locale: 'ar',
      region: 'EU',
      consent: false,
      messages: { subject: 'موضوع', thread: 'محادثة' },
    };
    submission = null;
    refresh();
  },
  { immediate: true }
);
onBeforeUnmount(() => controller.abort());
</script>

<template>
  <section class="flex flex-col gap-3" :aria-busy="busy">
    <h3>{{ t('PANEL_F33.TITLE') }}</h3>
    <p v-if="busy" role="status">{{ t('PANEL_F33.WORKING') }}</p>
    <p v-if="error" role="alert">{{ error }}</p>
    <button type="button" :disabled="busy" @click="refresh">
      {{ t('PANEL_F33.RELOAD') }}
    </button>
    <p v-if="!busy && !error && !rows.length">{{ t('PANEL_F33.EMPTY') }}</p>
    <fieldset :disabled="busy || !actor" class="flex flex-col gap-4">
      <form class="flex flex-col gap-2" @submit.prevent="create">
        <select v-model="form.locale" :aria-label="t('PANEL_F33.LOCALE')">
          <option
            v-for="code in ['ar', 'en-US', 'he', 'hi-IN', 'bn-IN', 'fr-FR']"
            :key="code"
          >
            {{ code }}
          </option>
        </select>
        <select v-model="form.region" :aria-label="t('PANEL_F33.REGION')">
          <option v-for="code in ['EU', 'IN', 'US']" :key="code">
            {{ code }}
          </option>
        </select>
        <input
          v-model="form.messages.subject"
          :aria-label="t('PANEL_F33.SUBJECT')"
          required
        />
        <input
          v-model="form.messages.thread"
          :aria-label="t('PANEL_F33.THREAD_LABEL')"
          required
        />
        <button type="submit">{{ t('PANEL_F33.CREATE') }}</button>
      </form>
      <label for="thread-39">{{ t('PANEL_F33.THREAD') }}</label>
      <input
        id="thread-39"
        v-model="conversation"
        type="number"
        min="1"
        @input="reset"
      />
      <article v-for="row in rows" :key="row.id" class="flex flex-col gap-2">
        <strong>{{ row.locale }}</strong>
        <button type="button" @click="change(row)">
          {{ row.consent ? t('PANEL_F33.DISABLE') : t('PANEL_F33.ENABLE') }}
        </button>
        <button type="button" @click="change(row, true)">
          {{ t('PANEL_F33.REMOVE') }}
        </button>
        <button
          v-if="row.consent"
          type="button"
          :disabled="!conversation"
          @click="preview(row)"
        >
          {{ t('PANEL_F33.VIEW') }}
        </button>
        <section
          v-if="selected === row.id && output"
          :lang="row.locale"
          :dir="row.direction"
        >
          <h4>{{ row.messages.subject }} {{ output.conversation_id }}</h4>
          <p>{{ row.messages.thread }}</p>
          <p v-for="(line, index) in output.entries" :key="index">{{ line }}</p>
          <button type="button" @click="preview(row, true)">
            {{ t('PANEL_F33.DOWNLOAD') }}
          </button>
        </section>
      </article>
    </fieldset>
  </section>
</template>
