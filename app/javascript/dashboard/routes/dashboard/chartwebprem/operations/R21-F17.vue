<script setup>
import { ref, watch } from 'vue';
import { useI18n } from 'vue-i18n';
import { useAbortableRequest } from 'dashboard/composables/useAbortableRequest';
import { configurationRequest } from '../configuration';

const props = defineProps({
  accountId: { type: [Number, String], required: true },
});
const { t } = useI18n();
const { run, abort, isPending } = useAbortableRequest();
const path = 'storage-partitions/snapshots';
const rows = ref([]);
const days = ref(30);
const pendingDelete = ref(null);
const error = ref('');
let captureKey;

function failure(status) {
  if (status === 409 || status === 404) return t('STORAGE_ARCHIVE.CONFLICT');
  if (status === 400) return t('STORAGE_ARCHIVE.INVALID');
  rows.value = [];
  if (status === 401 || status === 403) return t('STORAGE_ARCHIVE.DENIED');
  return t('STORAGE_ARCHIVE.DOWN');
}

function operation(action, row) {
  if (action === 'capture') {
    captureKey ||= crypto.randomUUID();
    return {
      path,
      method: 'POST',
      key: captureKey,
      body: { schema_version: 1, retention_days: days.value },
    };
  }
  const target = path + '/' + row.id;
  if (action === 'verify') return { path: target };
  const deleting = action === 'delete';
  return {
    path: deleting ? target : target + '/restore',
    method: deleting ? 'DELETE' : 'POST',
    body: { schema_version: 1, expected_version: row.version },
  };
}

async function execute(action, row) {
  if (isPending.value) return;
  pendingDelete.value = null;
  error.value = '';
  try {
    const items = await run(async signal => {
      const accountId = props.accountId;
      const request = options =>
        configurationRequest({ accountId, signal, ...options });
      if (action !== 'list') {
        const result = await request(operation(action, row));
        if (signal.aborted) return undefined;
        if (action === 'verify')
          return rows.value.map(item => (item.id === row.id ? result : item));
        if (action === 'capture') captureKey = null;
      }
      return (await request({ path })).items;
    });
    if (items) rows.value = items;
  } catch (e) {
    error.value = failure(e.status);
  }
}

watch(days, () => {
  captureKey = null;
});
watch(
  () => props.accountId,
  () => {
    abort();
    captureKey = null;
    rows.value = [];
    execute('list');
  },
  { immediate: true }
);
</script>

<template>
  <section class="flex flex-col gap-3" :aria-busy="isPending">
    <h3 class="font-medium">{{ t('STORAGE_ARCHIVE.TITLE') }}</h3>
    <p>{{ t('STORAGE_ARCHIVE.INFO') }}</p>
    <form
      class="flex flex-wrap items-end gap-3"
      @submit.prevent="execute('capture')"
    >
      <label for="storage-retention">{{ t('STORAGE_ARCHIVE.DAYS') }}</label>
      <input
        id="storage-retention"
        v-model.number="days"
        class="mb-0"
        type="number"
        min="7"
        max="3650"
        required
        :disabled="isPending"
      />
      <button
        type="submit"
        :disabled="isPending"
        class="rounded-lg bg-n-brand px-3 py-2 text-white"
      >
        {{ t('STORAGE_ARCHIVE.CREATE') }}
      </button>
      <button type="button" :disabled="isPending" @click="execute('list')">
        {{ t('STORAGE_ARCHIVE.REFRESH') }}
      </button>
    </form>
    <p v-if="error" role="alert">{{ error }}</p>
    <p v-if="isPending" role="status">{{ t('STORAGE_ARCHIVE.BUSY') }}</p>
    <p v-else-if="!error && !rows.length">{{ t('STORAGE_ARCHIVE.EMPTY') }}</p>
    <article
      v-for="row in rows"
      :key="row.id"
      class="flex flex-col gap-2 rounded-xl border border-n-weak p-3"
    >
      <h4>
        {{ row.payload.captured_at }}
        {{ t('STORAGE_ARCHIVE.VERSION', { version: row.version }) }}
      </h4>
      <p>
        {{ t('STORAGE_ARCHIVE.COUNT', { count: row.payload.count }) }}
        {{
          t('STORAGE_ARCHIVE.RETAIN', {
            date: new Date(row.payload.retain_until * 1000).toISOString(),
          })
        }}
      </p>
      <p v-if="row.payload.restored_at">
        {{ t('STORAGE_ARCHIVE.RESTORED', { date: row.payload.restored_at }) }}
      </p>
      <p class="break-all">
        {{ t('STORAGE_ARCHIVE.DIGEST') }}
        <code>{{ row.payload.object_sha256 }}</code>
      </p>
      <p v-if="row.archive_matches !== undefined" role="status">
        {{
          row.archive_matches
            ? t('STORAGE_ARCHIVE.GOOD')
            : t('STORAGE_ARCHIVE.BAD')
        }}
      </p>
      <div class="flex flex-wrap gap-3 text-n-brand">
        <button :disabled="isPending" @click="execute('verify', row)">
          {{ t('STORAGE_ARCHIVE.VERIFY') }}
        </button>
        <button :disabled="isPending" @click="execute('restore', row)">
          {{ t('STORAGE_ARCHIVE.RESTORE') }}
        </button>
        <template v-if="pendingDelete === row.id">
          <button :disabled="isPending" @click="execute('delete', row)">
            {{ t('STORAGE_ARCHIVE.CONFIRM') }}
          </button>
          <button @click="pendingDelete = null">
            {{ t('STORAGE_ARCHIVE.CANCEL') }}
          </button>
        </template>
        <button
          v-else
          :disabled="isPending || row.payload.retain_until * 1000 > Date.now()"
          @click="pendingDelete = row.id"
        >
          {{ t('STORAGE_ARCHIVE.PURGE') }}
        </button>
      </div>
    </article>
  </section>
</template>
