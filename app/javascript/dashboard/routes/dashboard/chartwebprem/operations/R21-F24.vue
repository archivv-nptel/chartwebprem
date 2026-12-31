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
const path = 'pdf-export/exports';
const board = ref(null);
const error = ref('');
let generation = 0;
let retry;
const brand = ref('#1857b5');
const proof = ref('');
let downloadUrl;

function release() {
  if (downloadUrl) URL.revokeObjectURL(downloadUrl);
  downloadUrl = null;
}

function clear() {
  generation += 1;
  abort();
  board.value = null;
  error.value = '';
  retry = null;
  brand.value = '#1857b5';
  proof.value = '';
  release();
}

function failure(status) {
  if ([401, 403, 404].includes(status)) return t('PDF_EXPORT.DENIED');
  if (status === 409) return t('PDF_EXPORT.CONFLICT');
  if (status === 400) return t('PDF_EXPORT.INVALID');
  return t('PDF_EXPORT.UNAVAILABLE');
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

function create() {
  send(
    {
      method: 'POST',
      body: {
        schema_version: 1,
        brand: brand.value,
        proof: proof.value.trim() || board.value.snapshot.proof,
      },
    },
    () => {
      proof.value = '';
      refresh();
    }
  );
}
function download(item) {
  release();
  send({ path: path + '/' + item.id + '/download', pdf: true }, blob => {
    if (blob.type !== 'application/pdf') throw new Error();
    downloadUrl = URL.createObjectURL(blob);
    const link = document.createElement('a');
    link.href = downloadUrl;
    link.download = 'report-' + item.id + '.pdf';
    link.click();
  });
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
      <h3 class="text-lg font-semibold">{{ t('PDF_EXPORT.TITLE') }}</h3>
      <button class="text-n-brand" :disabled="isPending" @click="refresh">
        {{ t('PDF_EXPORT.REFRESH') }}
      </button>
    </div>
    <p v-if="error" role="alert">{{ error }}</p>
    <p v-if="isPending" role="status">{{ t('PDF_EXPORT.LOADING') }}</p>
    <template v-if="board">
      <p>{{ t('PDF_EXPORT.TEXT') }}</p>
      <details>
        <summary>{{ t('PDF_EXPORT.DIGEST') }}</summary>
        <code class="break-all">{{ board.snapshot.digest }}</code>
      </details>
      <details>
        <summary>{{ t('PDF_EXPORT.CUSTOM') }}</summary>
        <label class="flex flex-col">
          <span>{{ t('PDF_EXPORT.USE') }}</span>
          <textarea v-model="proof" rows="2" maxlength="4096" />
        </label>
      </details>
      <div class="flex flex-wrap items-end gap-3">
        <label class="flex flex-col">
          <span>{{ t('PDF_EXPORT.COLOR') }}</span>
          <input
            v-model="brand"
            type="color"
            :aria-label="t('PDF_EXPORT.COLOR')"
          />
        </label>
        <button
          class="rounded-lg bg-n-brand px-3 py-2 text-white"
          :disabled="isPending"
          @click="create"
        >
          {{ t('PDF_EXPORT.CREATE') }}
        </button>
      </div>
      <p v-if="!board.items.length">{{ t('PDF_EXPORT.EMPTY') }}</p>
      <article
        v-for="item in board.items"
        :key="item.id"
        class="flex flex-col gap-1 border-b border-n-weak py-2"
      >
        <strong>{{
          item.payload.phase === 'ready'
            ? t('PDF_EXPORT.READY')
            : item.payload.phase === 'queued'
              ? t('PDF_EXPORT.QUEUED')
              : t('PDF_EXPORT.EXPIRED')
        }}</strong>
        <code class="break-all">{{ item.payload.digest }}</code>
        <template v-if="item.payload.phase === 'ready'">
          <span>{{
            t('PDF_EXPORT.DUE', {
              date: new Date(item.payload.expires_at).toLocaleString(),
            })
          }}</span>
          <button
            class="self-start text-n-brand"
            :disabled="isPending"
            @click="download(item)"
          >
            {{ t('PDF_EXPORT.DOWNLOAD') }}
          </button>
        </template>
      </article>
    </template>
  </section>
</template>
