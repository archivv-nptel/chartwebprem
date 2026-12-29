<script setup>
import { onMounted, ref } from 'vue';
import { useI18n } from 'vue-i18n';
import { useAbortableRequest } from 'dashboard/composables/useAbortableRequest';
import { configurationRequest } from '../configuration';

const props = defineProps({
  accountId: { type: [Number, String], required: true },
});
const { t } = useI18n();
const { run, isPending } = useAbortableRequest();
const path = 'hybrid-search/checkpoints';
const portal = ref('');
const query = ref('');
const items = ref([]);
const results = ref(null);
const error = ref('');
let submission;

function failure(status) {
  if ([401, 403].includes(status)) {
    items.value = [];
    return t('PORTAL_SEARCH.DENIED');
  }
  if ([400, 404].includes(status)) return t('PORTAL_SEARCH.INVALID');
  if (status === 409) return t('PORTAL_SEARCH.CONFLICT');
  return t('PORTAL_SEARCH.FAILED');
}

async function capture(request, item) {
  const body = {
    schema_version: 1,
    portal_id: item?.payload.portal_id || portal.value,
    after_id: item?.payload.next_after_id || 0,
  };
  const snapshot = JSON.stringify(body);
  if (submission?.snapshot !== snapshot)
    submission = { snapshot, key: crypto.randomUUID() };
  await request({ path, method: 'POST', key: submission.key, body });
  submission = null;
}

async function execute(action, item) {
  if (isPending.value) return;
  error.value = '';
  results.value = null;
  try {
    await run(async signal => {
      const request = args =>
        configurationRequest({ accountId: props.accountId, signal, ...args });
      const body = { schema_version: 1, expected_version: item?.version };
      if (action === 'search') {
        const data = await request({
          path: path + '/' + item.id + '/search',
          method: 'POST',
          body: { ...body, query: query.value },
        });
        if (!signal.aborted) results.value = data;
        return;
      }
      if (action === 'create') await capture(request, item);
      else if (item)
        await request({
          path: path + '/' + item.id,
          method: action === 'refresh' ? 'PATCH' : 'DELETE',
          body,
        });
      if (signal.aborted) return;
      const data = await request({ path });
      if (!signal.aborted) items.value = data.checkpoints;
    });
  } catch (e) {
    error.value = failure(e.status);
  }
}
onMounted(() => execute());
</script>

<template>
  <section class="p-4 border rounded-lg border-n-weak">
    <h3>{{ t('PORTAL_SEARCH.TITLE') }}</h3>
    <form class="flex items-center gap-3" @submit.prevent="execute('create')">
      <label>
        <span>{{ t('PORTAL_SEARCH.PORTAL') }}</span>
        <input v-model.number="portal" type="number" min="1" required />
      </label>
      <button class="text-n-blue-11" :disabled="isPending">
        {{ t('PORTAL_SEARCH.CREATE') }}
      </button>
    </form>
    <button :disabled="isPending" @click="execute()">
      {{ t('PORTAL_SEARCH.RELOAD') }}
    </button>
    <p v-if="error" role="alert">{{ error }}</p>
    <p v-else-if="isPending" role="status">{{ t('PORTAL_SEARCH.BUSY') }}</p>
    <p v-else-if="!items.length">{{ t('PORTAL_SEARCH.EMPTY') }}</p>
    <label v-if="items.length">
      <span>{{ t('PORTAL_SEARCH.QUERY') }}</span>
      <input
        v-model.trim="query"
        maxlength="512"
        :disabled="isPending"
        @input="results = null"
      />
    </label>
    <div v-for="item in items" :key="item.id" class="flex flex-wrap gap-3 py-2">
      <span>{{
        t('PORTAL_SEARCH.PAGE', {
          portal: item.payload.portal_id,
          start: item.payload.after_id,
          count: Object.keys(item.payload.versions).length,
        })
      }}</span>
      <button :disabled="!query || isPending" @click="execute('search', item)">
        {{ t('PORTAL_SEARCH.SEARCH') }}
      </button>
      <button :disabled="isPending" @click="execute('refresh', item)">
        {{ t('PORTAL_SEARCH.REFRESH') }}
      </button>
      <button
        v-if="item.payload.next_after_id"
        :disabled="isPending"
        @click="execute('create', item)"
      >
        {{ t('PORTAL_SEARCH.NEXT') }}
      </button>
      <button :disabled="isPending" @click="execute('delete', item)">
        {{ t('PORTAL_SEARCH.DELETE') }}
      </button>
    </div>
    <div v-if="results" role="status">
      <p v-if="results.mode === 'hybrid_rrf'">
        {{ t('PORTAL_SEARCH.REMOTE') }}
      </p>
      <p v-else-if="results.mode === 'degraded_bm25_only'">
        {{ t('PORTAL_SEARCH.LOCAL') }}
      </p>
      <p v-if="!results.results.length">{{ t('PORTAL_SEARCH.NONE') }}</p>
      <a
        v-for="row in results.results"
        :key="row.id"
        class="block text-n-blue-11"
        :href="row.path"
        target="_blank"
        rel="noopener noreferrer"
      >
        <span>{{ row.title }}</span>
      </a>
    </div>
  </section>
</template>
