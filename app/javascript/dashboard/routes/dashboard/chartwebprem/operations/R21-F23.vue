<script setup>
import { ref, watch, onBeforeUnmount, onMounted } from 'vue';
import { useI18n } from 'vue-i18n';
import { useAbortableRequest } from 'dashboard/composables/useAbortableRequest';
import { configurationRequest } from '../configuration';

const props = defineProps({
  accountId: { type: [Number, String], required: true },
});
const { t } = useI18n();
const { run, isPending, abort } = useAbortableRequest();
const path = 'embedded-analytics/reports';
const board = ref(null);
const error = ref('');
let generation = 0;
let retry;
const cadence = ref('weekly');
const frame = ref(null);
const source = ref('');
let token;
let expiry;

function closeEmbed() {
  clearTimeout(expiry);
  token = null;
  source.value = '';
}

function clear() {
  generation += 1;
  abort();
  board.value = null;
  error.value = '';
  retry = null;
  closeEmbed();
  cadence.value = 'weekly';
}

function failure(status) {
  if ([401, 403, 404].includes(status)) return t('ANALYTICS.DENIED');
  if (status === 409) return t('ANALYTICS.CONFLICT');
  if (status === 400) return t('ANALYTICS.INVALID');
  return t('ANALYTICS.UNAVAILABLE');
}

async function send(options = {}, receive = null) {
  if (isPending.value) return;
  const epoch = generation;
  error.value = '';
  const accountId = props.accountId;
  try {
    if (options.body) {
      const fingerprint = JSON.stringify(options);
      if (retry?.fingerprint !== fingerprint)
        retry = { fingerprint, key: crypto.randomUUID() };
      options.key = retry.key;
    }
    const data = await run(signal =>
      configurationRequest({ path, ...options, accountId, signal })
    );
    if (epoch !== generation || data === undefined) return;
    if (options.method) retry = null;
    if (receive) receive(data);
    else board.value = data;
  } catch (e) {
    if (epoch !== generation) return;
    if ([401, 403, 404].includes(e.status)) clear();
    if ([400, 409].includes(e.status)) retry = null;
    error.value = failure(e.status);
  }
}

function refresh() {
  send();
}

function authorizeFrame() {
  if (!token || !source.value) return;
  frame.value?.contentWindow?.postMessage(
    { type: 'contracts.bi.embed.jwt.v1', token },
    new URL(source.value).origin
  );
  token = null;
}
function startEmbed() {
  closeEmbed();
  send(
    {
      path: path + '/embed',
      method: 'POST',
      body: { schema_version: 1, proof: board.value.snapshot.proof },
    },
    data => {
      const uri = new URL(data.url);
      const remaining = Math.min(data.expires_at * 1000 - Date.now(), 60000);
      if (
        uri.protocol !== 'https:' ||
        uri.username ||
        uri.password ||
        uri.search ||
        uri.hash ||
        !(remaining > 0)
      )
        throw new Error();
      token = data.token;
      source.value = data.url;
      expiry = setTimeout(() => {
        closeEmbed();
        error.value = t('ANALYTICS.EXPIRED');
      }, remaining);
    }
  );
}
function schedule() {
  send(
    { method: 'POST', body: { schema_version: 1, cadence: cadence.value } },
    refresh
  );
}
function remove(item) {
  send(
    {
      method: 'DELETE',
      path: path + '/' + item.id,
      body: { schema_version: 1, expected_version: item.version },
    },
    refresh
  );
}
function hideWhenBackgrounded() {
  if (document.hidden) closeEmbed();
}
onMounted(() =>
  document.addEventListener('visibilitychange', hideWhenBackgrounded)
);
onBeforeUnmount(() =>
  document.removeEventListener('visibilitychange', hideWhenBackgrounded)
);

watch(
  () => props.accountId,
  () => {
    clear();
    refresh();
  },
  { immediate: true, flush: 'sync' }
);
onMounted(() => window.addEventListener('focus', refresh));
onBeforeUnmount(() => {
  window.removeEventListener('focus', refresh);
  clear();
});
</script>

<template>
  <section class="flex flex-col gap-3" :aria-busy="isPending">
    <div class="flex items-center justify-between gap-2">
      <h3 class="text-lg font-semibold">{{ t('ANALYTICS.TITLE') }}</h3>
      <button class="text-n-brand" :disabled="isPending" @click="refresh">
        {{ t('ANALYTICS.REFRESH') }}
      </button>
    </div>
    <p v-if="error" role="alert">{{ error }}</p>
    <p v-if="isPending" role="status">{{ t('ANALYTICS.LOADING') }}</p>
    <template v-if="board">
      <strong>{{ t('ANALYTICS.TOTAL') }}</strong>
      <div class="flex flex-wrap gap-4">
        <div
          v-for="(count, key) in board.snapshot.report.counts"
          :key="key"
          class="flex flex-col rounded-lg border border-n-weak p-3"
        >
          <span class="capitalize">{{ key }}</span>
          <strong>{{ count }}</strong>
        </div>
      </div>
      <details>
        <summary>{{ t('ANALYTICS.SNAPSHOT') }}</summary>
        <code class="break-all">{{ board.snapshot.digest }}</code>
        <textarea
          :aria-label="t('ANALYTICS.PROOF')"
          :value="board.snapshot.proof"
          readonly
          rows="2"
        />
      </details>
      <button
        v-if="!source"
        class="self-start text-n-brand"
        :disabled="isPending"
        @click="startEmbed"
      >
        {{ t('ANALYTICS.OPEN') }}
      </button>
      <template v-else>
        <button class="self-start text-n-brand" @click="closeEmbed">
          {{ t('ANALYTICS.CLOSE') }}
        </button>
        <iframe
          ref="frame"
          :src="source"
          :title="t('ANALYTICS.FRAME')"
          class="h-96 w-full"
          sandbox="allow-scripts allow-same-origin"
          referrerpolicy="no-referrer"
          @load="authorizeFrame"
        />
      </template>
      <div class="flex flex-wrap items-end gap-3">
        <label class="flex flex-col">
          <span>{{ t('ANALYTICS.INTERVAL') }}</span>
          <select v-model="cadence">
            <option value="daily">{{ t('ANALYTICS.DAILY') }}</option>
            <option value="weekly">{{ t('ANALYTICS.WEEKLY') }}</option>
            <option value="monthly">{{ t('ANALYTICS.MONTHLY') }}</option>
          </select>
        </label>
        <button
          :disabled="isPending"
          class="rounded-lg bg-n-brand px-3 py-2 text-white"
          @click="schedule"
        >
          {{ t('ANALYTICS.CREATE') }}
        </button>
      </div>
      <p v-if="!board.items.length">{{ t('ANALYTICS.EMPTY') }}</p>
      <article
        v-for="item in board.items"
        :key="item.id"
        class="flex flex-col gap-1 border-b border-n-weak py-2"
      >
        <span>{{
          t('ANALYTICS.SCHEDULED', {
            cadence: item.payload.cadence,
            date: new Date(item.payload.due_at).toLocaleString(),
          })
        }}</span>
        <details v-if="item.payload.report">
          <summary>{{ t('ANALYTICS.REPORT') }}</summary>
          <div
            v-for="(count, key) in item.payload.report.counts"
            :key="key"
            class="flex gap-2"
          >
            <span>{{ key }}</span>
            <strong>{{ count }}</strong>
          </div>
        </details>
        <button
          class="self-start text-n-ruby-11"
          :disabled="isPending"
          @click="remove(item)"
        >
          {{ t('ANALYTICS.CANCEL') }}
        </button>
      </article>
    </template>
  </section>
</template>
