<script setup>
import { ref, watch, onBeforeUnmount } from 'vue';
import { useI18n } from 'vue-i18n';
import { configurationRequest } from '../configuration';
const props = defineProps({
  accountId: { type: [Number, String], required: true },
});
const { t } = useI18n();
const path = 'autonomous-agent/runs';
const id = ref('');
const goal = ref('review');
const rows = ref([]);
const busy = ref(false);
const error = ref('');
let controller;
let retry;

async function send(options, commit) {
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
    if (!active.signal.aborted) commit(data);
  } catch (e) {
    if (active.signal.aborted) return;
    error.value = t('AGENT_RUNS.FAILED');
    if (e.status === 409) error.value = t('AGENT_RUNS.STALE');
    if ([401, 403, 404].includes(e.status)) {
      rows.value = [];
      error.value = t('AGENT_RUNS.DENIED');
    }
  } finally {
    if (!active.signal.aborted) busy.value = false;
  }
}
function refresh() {
  return send({}, data => {
    rows.value = data.items;
  });
}
function create() {
  const body = {
    schema_version: 1,
    conversation_id: Number(id.value),
    goal: goal.value,
  };
  const fingerprint = JSON.stringify(body);
  if (retry?.fingerprint !== fingerprint)
    retry = { fingerprint, key: crypto.randomUUID() };
  return send({ method: 'POST', body, key: retry.key }, row => {
    rows.value = [row, ...rows.value.filter(old => old.id !== row.id)];
    retry = null;
  });
}
function advance(row, operation) {
  const body = { schema_version: 1, expected_version: row.version };
  if (operation) body.operation = operation;
  return send(
    { method: operation ? 'PATCH' : 'DELETE', path: path + '/' + row.id, body },
    data => {
      rows.value = rows.value.filter(old => old.id !== row.id);
      if (data) rows.value.unshift(data);
    }
  );
}
watch(
  () => props.accountId,
  () => {
    controller?.abort();
    controller = new AbortController();
    busy.value = false;
    retry = null;
    rows.value = [];
    id.value = '';
    goal.value = 'review';
    refresh();
  },
  { immediate: true }
);
onBeforeUnmount(() => controller.abort());
</script>

<template>
  <section class="flex flex-col gap-3" :aria-busy="busy">
    <h3>{{ t('AGENT_RUNS.TITLE') }}</h3>
    <p v-if="error" role="alert">{{ error }}</p>
    <p v-if="busy" role="status">{{ t('AGENT_RUNS.WORKING') }}</p>
    <button type="button" :disabled="busy" @click="refresh">
      {{ t('AGENT_RUNS.RELOAD') }}
    </button>
    <p v-if="!busy && !error && !rows.length">{{ t('AGENT_RUNS.EMPTY') }}</p>
    <fieldset :disabled="busy" class="flex flex-col gap-4">
      <form class="flex flex-col gap-2" @submit.prevent="create">
        <label for="agent-ticket">{{ t('AGENT_RUNS.ID') }}</label>
        <input id="agent-ticket" v-model="id" type="number" min="1" required />
        <select v-model="goal" :aria-label="t('AGENT_RUNS.GOAL')">
          <option value="review">{{ t('AGENT_RUNS.REVIEW') }}</option>
          <option value="handoff">{{ t('AGENT_RUNS.HANDOFF') }}</option>
        </select>
        <button type="submit">{{ t('AGENT_RUNS.CREATE') }}</button>
      </form>
      <article v-for="row in rows" :key="row.id" class="flex flex-col gap-2">
        <strong>{{ row.conversation_id }} {{ row.stage }}</strong>
        <p>
          {{
            row.goal === 'review'
              ? t('AGENT_RUNS.REVIEW')
              : t('AGENT_RUNS.HANDOFF')
          }}
        </p>
        <progress
          :value="row.cursor"
          :max="row.steps.length"
          :aria-label="row.stage"
        />
        <p v-if="row.cursor">
          {{ t('AGENT_RUNS.COUNT') }} {{ row.message_count }}
          {{ row.observed_status }}
        </p>
        <p v-if="row.note_id">{{ t('AGENT_RUNS.NOTE') }} {{ row.note_id }}</p>
        <button
          v-if="row.stage === 'planned'"
          type="button"
          @click="advance(row, 'approve')"
        >
          {{ t('AGENT_RUNS.APPROVE') }}
        </button>
        <button
          v-if="row.stage === 'approved'"
          type="button"
          @click="advance(row, 'step')"
        >
          {{ t('AGENT_RUNS.STEP') }}
        </button>
        <button
          v-if="row.stage !== 'completed'"
          type="button"
          @click="advance(row, null)"
        >
          {{ t('AGENT_RUNS.REMOVE') }}
        </button>
      </article>
    </fieldset>
  </section>
</template>
