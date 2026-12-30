<script setup>
import { ref, watch, computed } from 'vue';
import { useI18n } from 'vue-i18n';
import { useAbortableRequest } from 'dashboard/composables/useAbortableRequest';
import { configurationRequest } from '../configuration';

const props = defineProps({
  accountId: { type: [Number, String], required: true },
});
const { t } = useI18n();
const { run, isPending, abort } = useAbortableRequest();
const board = ref(null);
const selection = ref(null);
const current = computed(() =>
  board.value?.articles.find(item => item.id === selection.value)
);
const error = ref('');
const path = 'edge-perf/benchmarks';
let pending;

function errorKey(status) {
  if ([401, 403, 404].includes(status)) return t('EDGE_PERF.DENIED');
  if (status === 409) return t('EDGE_PERF.CONFLICT');
  if (status === 429) return t('EDGE_PERF.LIMIT');
  return t('EDGE_PERF.ERROR');
}

async function request(create = false) {
  if (isPending.value || (create && (!current.value || board.value.disabled)))
    return;
  error.value = '';
  const accountId = props.accountId;
  try {
    let options = {};
    if (create) {
      const { id, version } = current.value;
      if (
        pending?.body.article_id !== id ||
        pending?.body.version !== version
      ) {
        pending = {
          key: crypto.randomUUID(),
          body: { schema_version: 1, article_id: id, version },
          method: 'POST',
        };
      }
      options = pending;
    }
    const value = await run(signal =>
      configurationRequest({ accountId, path, signal, ...options })
    );
    if (!value || props.accountId !== accountId) return;
    if (create) {
      board.value.items = [
        value,
        ...board.value.items.filter(item => item.id !== value.id),
      ].slice(0, 20);
      pending = null;
    } else {
      board.value = value;
      if (!current.value) selection.value = value.articles[0]?.id ?? null;
    }
  } catch (e) {
    if (props.accountId !== accountId) return;
    if ([401, 403, 404, 409].includes(e.status)) pending = null;
    board.value = null;
    error.value = errorKey(e.status);
  }
}

watch(
  () => props.accountId,
  () => {
    abort();
    pending = null;
    selection.value = null;
    board.value = null;
    request();
  },
  { immediate: true }
);
</script>

<template>
  <section class="flex flex-col gap-4" :aria-busy="isPending">
    <div class="flex items-center justify-between gap-2">
      <h3 class="text-lg font-semibold">{{ t('EDGE_PERF.TITLE') }}</h3>
      <button class="text-n-brand" :disabled="isPending" @click="request()">
        {{ t('EDGE_PERF.REFRESH') }}
      </button>
    </div>
    <p v-if="error" role="alert">{{ error }}</p>
    <p v-if="isPending" role="status">{{ t('EDGE_PERF.RUNNING') }}</p>
    <template v-if="board">
      <p>{{ t('EDGE_PERF.DETAIL') }}</p>
      <p v-if="board.disabled" role="status">{{ t('EDGE_PERF.DISABLED') }}</p>
      <p v-else-if="!board.articles.length">{{ t('EDGE_PERF.EMPTY') }}</p>
      <div v-else class="flex flex-wrap gap-2">
        <label class="flex flex-col gap-1">
          {{ t('EDGE_PERF.ARTICLE') }}
          <select v-model="selection" :disabled="isPending" class="max-w-xs">
            <option
              v-for="item in board.articles"
              :key="item.id"
              :value="item.id"
            >
              {{
                t('EDGE_PERF.CHOICE', {
                  title: item.title,
                  locale: item.locale,
                })
              }}
            </option>
          </select>
        </label>
        <button
          class="self-end rounded-lg bg-n-brand px-3 py-2 text-white"
          :disabled="isPending || !current"
          @click="request(true)"
        >
          {{ t('EDGE_PERF.RUN') }}
        </button>
      </div>
      <h4 class="font-medium">{{ t('EDGE_PERF.HISTORY') }}</h4>
      <p v-if="!board.items.length">{{ t('EDGE_PERF.NO_RUNS') }}</p>
      <article
        v-for="item in board.items"
        :key="item.id"
        class="flex flex-col gap-1 border-b border-n-weak py-2"
      >
        <strong>{{
          t('EDGE_PERF.RESULT', {
            id: item.payload.article_id,
            pct: item.payload.reduction_pct,
          })
        }}</strong>
        <span>{{
          t('EDGE_PERF.TIMES', {
            before: item.payload.p95_baseline_us,
            after: item.payload.p95_cached_us,
          })
        }}</span>
        <span>{{
          item.payload.met_target ? t('EDGE_PERF.MET') : t('EDGE_PERF.MISSED')
        }}</span>
        <time :datetime="item.created_at">{{
          new Date(item.created_at).toLocaleString()
        }}</time>
      </article>
    </template>
  </section>
</template>
