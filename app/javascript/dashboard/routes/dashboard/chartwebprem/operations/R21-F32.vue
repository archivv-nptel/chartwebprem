<script setup>
import { ref, watch, onBeforeUnmount } from 'vue';
import { useI18n } from 'vue-i18n';
import { configurationRequest } from '../configuration';

const props = defineProps({
  accountId: { type: [Number, String], required: true },
});
const { t } = useI18n();
const path = 'plugin-runtime/extensions';
const form = ref({ origin: '', slug: '' });
const rows = ref([]);
const busy = ref(false);
const error = ref('');
const conversation = ref('');
const selected = ref(null);
const includePriority = ref(false);
let expires;
const actor = ref(null);
let controller;
let submission;

function reset() {
  selected.value = null;
  clearTimeout(expires);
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
    error.value = t('PANEL_F32.FAILED');
    if (e.status === 409) error.value = t('PANEL_F32.STALE');
    if ([401, 403, 404].includes(e.status)) {
      rows.value = [];
      actor.value = null;
      error.value = t('PANEL_F32.DENIED');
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
  const capabilities = ['read_tickets'];
  if (includePriority.value) capabilities.push('read_priority');
  const body = { schema_version: 1, ...form.value, capabilities };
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
  if (!remove) body.enabled = !row.enabled;
  return send(
    { path: path + '/' + row.id, method: remove ? 'DELETE' : 'PATCH', body },
    item => {
      rows.value = rows.value.filter(old => old.id !== row.id);
      if (item) rows.value.unshift(item);
    }
  );
}

const sameOrigin = window.location.origin;
const frame = ref([]);
let budget = 0;
function openWidget(row) {
  reset();
  if (
    !row.capabilities?.includes('read_tickets') ||
    new URL(row.origin).origin === sameOrigin
  )
    return;
  budget = 8;
  expires = setTimeout(reset, 60000);
  selected.value = row;
}
function handleMessage(event) {
  const row = selected.value;
  const source = frame.value[0]?.contentWindow;
  if (!row || !source || event.source !== source || event.origin !== row.origin)
    return;
  if (event.data?.type !== 'read_tickets' || busy.value) return;
  if (budget <= 0) {
    reset();
    error.value = t('PANEL_F32.BUDGET');
    return;
  }
  budget -= 1;
  const body = {
    schema_version: 1,
    expected_version: row.version,
    conversation_id: Number(conversation.value),
  };
  send({ path: path + '/' + row.id + '/read', method: 'POST', body }, data => {
    if (
      selected.value === row &&
      frame.value[0]?.contentWindow === source &&
      data.manifest === row.manifest
    )
      source.postMessage(data, row.origin);
  });
}
window.addEventListener('message', handleMessage);
onBeforeUnmount(() => window.removeEventListener('message', handleMessage));

watch(
  () => props.accountId,
  () => {
    controller?.abort();
    controller = new AbortController();
    busy.value = false;
    actor.value = null;
    rows.value = [];
    conversation.value = '';
    form.value = { origin: '', slug: '' };
    submission = null;
    includePriority.value = false;
    refresh();
  },
  { immediate: true }
);
onBeforeUnmount(() => {
  reset();
  controller.abort();
});
</script>

<template>
  <section class="flex flex-col gap-3" :aria-busy="busy">
    <h3>{{ t('PANEL_F32.TITLE') }}</h3>
    <p v-if="busy" role="status">{{ t('PANEL_F32.WORKING') }}</p>
    <p v-if="error" role="alert">{{ error }}</p>
    <button type="button" :disabled="busy" @click="refresh">
      {{ t('PANEL_F32.RELOAD') }}
    </button>
    <p v-if="!busy && !error && !rows.length">{{ t('PANEL_F32.EMPTY') }}</p>
    <fieldset :disabled="busy || !actor" class="flex flex-col gap-4">
      <form class="flex flex-col gap-2" @submit.prevent="create">
        <input
          v-model="form.slug"
          :aria-label="t('PANEL_F32.SLUG')"
          :placeholder="t('PANEL_F32.SLUG')"
          required
        />
        <input
          v-model="form.origin"
          type="url"
          :aria-label="t('PANEL_F32.ORIGIN')"
          :placeholder="t('PANEL_F32.ORIGIN')"
          required
        />
        <label for="grant-priority">{{ t('PANEL_F32.PRIORITY') }}</label>
        <input id="grant-priority" v-model="includePriority" type="checkbox" />
        <button type="submit">{{ t('PANEL_F32.CREATE') }}</button>
      </form>
      <label for="thread-38">{{ t('PANEL_F32.THREAD') }}</label>
      <input
        id="thread-38"
        v-model="conversation"
        type="number"
        min="1"
        @input="reset"
      />
      <article v-for="row in rows" :key="row.id" class="flex flex-col gap-2">
        <strong>{{ row.slug }}</strong>
        <button type="button" @click="change(row)">
          {{ row.enabled ? t('PANEL_F32.DISABLE') : t('PANEL_F32.ENABLE') }}
        </button>
        <button type="button" @click="change(row, true)">
          {{ t('PANEL_F32.REMOVE') }}
        </button>
        <p>{{ row.origin }}</p>
        <p>{{ row.capabilities?.join(', ') }}</p>
        <button
          v-if="row.enabled && selected?.id !== row.id"
          type="button"
          :disabled="!conversation || row.origin === sameOrigin"
          @click="openWidget(row)"
        >
          {{ t('PANEL_F32.OPEN') }}
        </button>
        <template v-if="selected?.id === row.id">
          <button type="button" @click="reset">
            {{ t('PANEL_F32.CLOSE') }}
          </button>
          <iframe
            ref="frame"
            :title="row.slug"
            sandbox="allow-scripts allow-same-origin"
            referrerpolicy="no-referrer"
            allow="camera 'none'; microphone 'none'; geolocation 'none'; payment 'none'"
            :src="row.origin"
          />
        </template>
      </article>
    </fieldset>
  </section>
</template>
