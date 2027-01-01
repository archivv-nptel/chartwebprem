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
const path = 'feature-flags/rollouts';
const board = ref(null);
const error = ref('');
let generation = 0;
let retry;
const source = ref('');
let channel;

function clear() {
  generation += 1;
  abort();
  board.value = null;
  error.value = '';
  retry = null;
  source.value = '';
}

function failure(status) {
  if ([401, 403, 404].includes(status)) return t('ROLLOUTS.DENIED');
  if (status === 409) return t('ROLLOUTS.CONFLICT');
  if (status === 400) return t('ROLLOUTS.INVALID');
  return t('ROLLOUTS.UNAVAILABLE');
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
onMounted(() => {
  if (typeof BroadcastChannel !== 'undefined') {
    channel = new BroadcastChannel('r21-rollouts');
    channel.onmessage = () => refresh();
  }
});
onBeforeUnmount(() => channel?.close());
function update() {
  source.value = '';
  channel?.postMessage('changed');
  refresh();
}
function apply() {
  try {
    const input = JSON.parse(source.value);
    if (!input || Array.isArray(input) || typeof input !== 'object')
      throw new Error();
    send({ method: 'POST', body: { ...input, schema_version: 1 } }, update);
  } catch {
    error.value = failure(400);
  }
}
function disable(item) {
  send(
    {
      method: 'POST',
      path: path + '/' + item.id + '/disable',
      body: { schema_version: 1, expected_version: item.version },
    },
    update
  );
}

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
      <h3 class="text-lg font-semibold">{{ t('ROLLOUTS.TITLE') }}</h3>
      <button class="text-n-brand" :disabled="isPending" @click="refresh">
        {{ t('ROLLOUTS.REFRESH') }}
      </button>
    </div>
    <p v-if="error" role="alert">{{ error }}</p>
    <p v-if="isPending" role="status">{{ t('ROLLOUTS.LOADING') }}</p>
    <template v-if="board">
      <label class="flex flex-col gap-2">
        <span>{{ t('ROLLOUTS.SOURCE') }}</span>
        <textarea v-model="source" maxlength="4096" rows="4" class="w-full" />
      </label>
      <button
        class="self-start rounded-lg bg-n-brand px-3 py-2 text-white"
        :disabled="isPending || !source"
        @click="apply"
      >
        {{ t('ROLLOUTS.APPLY') }}
      </button>
      <p v-if="!board.items.length">{{ t('ROLLOUTS.EMPTY') }}</p>
      <article
        v-for="item in board.items"
        :key="item.id"
        class="flex flex-col gap-1 border-b border-n-weak py-2"
      >
        <strong>{{ item.payload.flag }}</strong>
        <span>{{
          t('ROLLOUTS.DETAIL', {
            revision: item.payload.revision,
            pct: item.payload.basis_points / 100,
            environment: item.payload.environment,
          })
        }}</span>
        <span>{{
          t('ROLLOUTS.VARIANT', { name: item.decision.variant })
        }}</span>
        <span v-if="item.status === 'disabled'">{{
          t('ROLLOUTS.DISABLED')
        }}</span>
        <button
          v-else
          class="self-start text-n-ruby-11"
          :disabled="isPending"
          @click="disable(item)"
        >
          {{ t('ROLLOUTS.DISABLE') }}
        </button>
      </article>
    </template>
  </section>
</template>
