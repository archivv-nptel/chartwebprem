<script setup>
import { ref, watch, onBeforeUnmount } from 'vue';
import { useI18n } from 'vue-i18n';
import { scopeFor, enqueue, recover, discardReply } from '../offlineQueue';
import { setBrowserAlerts } from '../offlinePush';
import { configurationRequest } from '../configuration';

const props = defineProps({
  accountId: { type: [Number, String], required: true },
});
const { t } = useI18n();
const path = 'offline-pwa/devices';
const form = ref({ device_id: crypto.randomUUID() });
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

const draft = ref('');
const last = ref(0);
const sent = ref(false);
function clear() {
  reset();
  draft.value = '';
  last.value = 0;
  sent.value = false;
}
function scope(row) {
  return scopeFor(props.accountId, actor.value, row);
}
function exitSession() {
  controller?.abort();
  rows.value = [];
  actor.value = null;
  conversation.value = '';
  clear();
}
window.addEventListener('chartwebprem-logout', exitSession);
onBeforeUnmount(() =>
  window.removeEventListener('chartwebprem-logout', exitSession)
);

async function restore(records, active) {
  if (!window.indexedDB) return;
  const queued = await Promise.all(
    records
      .filter(row => row.queue_key)
      .map(async row => {
        const pending = await recover(scope(row), row.queue_key);
        return pending ? { ...pending, id: row.id } : null;
      })
  );
  if (active.signal.aborted) return;
  const item = queued.find(Boolean);
  if (item) {
    selected.value = item;
    output.value = item.id;
    conversation.value = String(item.body.conversation_id);
    last.value = item.body.last_message_id;
  }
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
    if (!active.signal.aborted) await apply(data);
  } catch (e) {
    if (active.signal.aborted) return;
    error.value = t('PANEL_F34.FAILED');
    if (e.status === 409) error.value = t('PANEL_F34.STALE');
    if ([401, 403, 404].includes(e.status)) {
      clear();
      rows.value = [];
      actor.value = null;
      error.value = t('PANEL_F34.DENIED');
    }
  } finally {
    if (!active.signal.aborted) busy.value = false;
  }
}
function refresh() {
  return send({}, data => {
    rows.value = data.items;
    actor.value = data.actor_id;
    return restore(data.items, controller);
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
async function change(row, remove = false) {
  if (output.value) return null;
  const body = { schema_version: 1, expected_version: row.version };
  if (!remove) {
    const active = controller;
    body.push_enabled = !row.push_enabled;
    busy.value = true;
    try {
      if (body.push_enabled || navigator.serviceWorker)
        await setBrowserAlerts(body.push_enabled);
    } catch {
      if (!active.signal.aborted) error.value = t('PANEL_F34.FAILED');
      return null;
    } finally {
      if (!active.signal.aborted) busy.value = false;
    }
    if (active.signal.aborted) return null;
  }
  return send(
    { path: path + '/' + row.id, method: remove ? 'DELETE' : 'PATCH', body },
    item => {
      rows.value = rows.value.filter(old => old.id !== row.id);
      if (item) rows.value.unshift(item);
    }
  );
}

async function queue(row) {
  const active = controller;
  const identity = scope(row);
  const body = {
    conversation_id: Number(conversation.value),
    last_message_id: Number(last.value),
    text: draft.value,
    expected_version: row.version,
    schema_version: 1,
  };
  busy.value = true;
  error.value = '';
  try {
    await enqueue(identity, row.queue_key, body, active.signal);
    if (active.signal.aborted) return;
    draft.value = '';
    sent.value = false;
    await restore([row], active);
  } catch {
    if (!active.signal.aborted) error.value = t('PANEL_F34.FAILED');
  } finally {
    if (!active.signal.aborted) busy.value = false;
  }
}

async function discard(row) {
  const active = controller;
  try {
    await discardReply(scope(row), selected.value.key);
    if (!active.signal.aborted) clear();
  } catch {
    if (!active.signal.aborted) error.value = t('PANEL_F34.FAILED');
  }
}

function deliver(row) {
  if (selected.value?.id !== row.id) return null;
  const { body, key } = selected.value;
  return send(
    { path: path + '/' + row.id + '/deliver', method: 'POST', body, key },
    async data => {
      rows.value = rows.value.map(old => (old.id === row.id ? data : old));
      const active = controller;
      await discard(row);
      if (!active.signal.aborted) sent.value = true;
    }
  );
}
function online() {
  if (!output.value && !busy.value && actor.value) refresh();
}
window.addEventListener('online', online);
onBeforeUnmount(() => window.removeEventListener('online', online));

watch(
  () => props.accountId,
  () => {
    controller?.abort();
    clear();
    controller = new AbortController();
    busy.value = false;
    actor.value = null;
    rows.value = [];
    conversation.value = '';
    form.value = { device_id: crypto.randomUUID() };
    submission = null;
    refresh();
  },
  { immediate: true }
);
onBeforeUnmount(() => controller.abort());
</script>

<template>
  <section class="flex flex-col gap-3" :aria-busy="busy">
    <h3>{{ t('PANEL_F34.TITLE') }}</h3>
    <p v-if="busy" role="status">{{ t('PANEL_F34.WORKING') }}</p>
    <p v-if="error" role="alert">{{ error }}</p>
    <button type="button" :disabled="busy || !!output" @click="refresh">
      {{ t('PANEL_F34.RELOAD') }}
    </button>
    <p v-if="!busy && !error && !rows.length">{{ t('PANEL_F34.EMPTY') }}</p>
    <fieldset :disabled="busy || !actor" class="flex flex-col gap-4">
      <form class="flex flex-col gap-2" @submit.prevent="create">
        <p>{{ t('PANEL_F34.KEEP') }}</p>
        <button type="submit">{{ t('PANEL_F34.CREATE') }}</button>
      </form>
      <label for="thread-40">{{ t('PANEL_F34.THREAD') }}</label>
      <input
        id="thread-40"
        v-model="conversation"
        type="number"
        min="1"
        :disabled="!!output"
      />
      <article v-for="row in rows" :key="row.id" class="flex flex-col gap-2">
        <strong>{{ row.device_id }}</strong>
        <button type="button" :disabled="!!output" @click="change(row)">
          {{
            row.push_enabled ? t('PANEL_F34.DISABLE') : t('PANEL_F34.ENABLE')
          }}
        </button>
        <button type="button" :disabled="!!output" @click="change(row, true)">
          {{ t('PANEL_F34.REMOVE') }}
        </button>
        <input
          v-model="last"
          :disabled="!!output"
          type="number"
          min="0"
          :aria-label="t('PANEL_F34.LAST')"
        />
        <textarea
          v-model="draft"
          :disabled="!!output"
          :aria-label="t('PANEL_F34.TEXT')"
        />
        <button
          type="button"
          :disabled="!draft.trim() || !conversation || !!output"
          @click="queue(row)"
        >
          {{ t('PANEL_F34.QUEUE') }}
        </button>
        <template v-if="output === row.id">
          <p>{{ selected.body.text }}</p>
          <button type="button" @click="deliver(row)">
            {{ t('PANEL_F34.SEND') }}
          </button>
          <button type="button" @click="discard(row)">
            {{ t('PANEL_F34.CLEAR') }}
          </button>
        </template>
        <p v-if="sent" role="status">{{ t('PANEL_F34.SENT') }}</p>
      </article>
    </fieldset>
  </section>
</template>
