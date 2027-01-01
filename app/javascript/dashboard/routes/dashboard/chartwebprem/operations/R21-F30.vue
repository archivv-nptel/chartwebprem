<script setup>
import { onBeforeUnmount, ref, watch } from 'vue';
import { useI18n } from 'vue-i18n';
import { configurationRequest } from '../configuration';

const props = defineProps({
  accountId: { type: [String, Number], required: true },
});
const { t } = useI18n();
const busy = ref(false);
const rows = ref([]);
const error = ref('');
const input = ref('');
let retry;
let controller;

const path = 'neural-ocr/jobs';
const result = ref(null);
const confirmId = ref(null);
function resetDetail() {
  result.value = null;
  confirmId.value = null;
}
function clear() {
  input.value = '';
  rows.value = [];
  retry = null;
  resetDetail();
}

async function request(operation) {
  if (busy.value) return;
  const active = new AbortController();
  controller = active;
  busy.value = true;
  error.value = '';
  const send = async (options = {}) => {
    const response = await configurationRequest({
      accountId: props.accountId,
      path,
      signal: active.signal,
      ...options,
    });
    active.signal.throwIfAborted();
    return response;
  };
  try {
    await operation(send);
  } catch (e) {
    if (active.signal.aborted) return;
    error.value = t('OCR_PANEL.FAILED');
    if (e.status === 409) error.value = t('OCR_PANEL.STALE');
    if ([401, 403, 404].includes(e.status)) {
      clear();
      error.value = t('OCR_PANEL.DENIED');
    }
  } finally {
    if (!active.signal.aborted) busy.value = false;
  }
}

function refresh() {
  return request(async send => {
    rows.value = (await send()).items;
  });
}

function read(row) {
  resetDetail();
  return request(async send => {
    result.value = (await send({ path: path + '/' + row.id })).result;
  });
}
function extract() {
  const id = Number(input.value);
  if (!Number.isSafeInteger(id) || id < 1) return;
  resetDetail();
  request(async send => {
    if (retry?.id !== id) retry = { id, key: crypto.randomUUID() };
    const row = await send({
      method: 'POST',
      key: retry.key,
      body: { schema_version: 1, attachment_id: id },
    });
    retry = null;
    rows.value = [row, ...rows.value.filter(item => item.id !== row.id)];
    result.value = (await send({ path: path + '/' + row.id })).result;
  });
}
function remove(row) {
  request(async send => {
    await send({
      method: 'DELETE',
      path: path + '/' + row.id,
      body: { schema_version: 1, expected_version: row.version },
    });
    rows.value = rows.value.filter(item => item.id !== row.id);
    resetDetail();
  });
}

watch(
  () => props.accountId,
  () => {
    controller?.abort();
    busy.value = false;
    clear();
    refresh();
  },
  { immediate: true }
);
onBeforeUnmount(() => controller?.abort());
</script>

<template>
  <section class="flex flex-col gap-3" :aria-busy="busy">
    <h3>{{ t('OCR_PANEL.TITLE') }}</h3>
    <p v-if="error" role="alert">{{ error }}</p>
    <p v-if="busy" role="status">{{ t('OCR_PANEL.BUSY') }}</p>
    <button type="button" :disabled="busy" @click="refresh">
      {{ t('OCR_PANEL.REFRESH') }}
    </button>
    <p v-if="!busy && !error && !rows.length">{{ t('OCR_PANEL.EMPTY') }}</p>
    <fieldset :disabled="busy" class="flex flex-col gap-3">
      <form @submit.prevent="extract">
        <label for="ocr-id">{{ t('OCR_PANEL.ID') }}</label>
        <input
          id="ocr-id"
          v-model="input"
          type="number"
          min="1"
          max="2147483647"
          required
        />
        <button type="submit">{{ t('OCR_PANEL.SUBMIT') }}</button>
      </form>
      <div v-for="row in rows" :key="row.id" class="flex items-center gap-3">
        <span>{{ row.attachment_id }} {{ row.engine }}</span>
        <button type="button" @click="read(row)">
          {{ t('OCR_PANEL.OPEN') }}
        </button>
        <template v-if="confirmId === row.id">
          <button type="button" @click="remove(row)">
            {{ t('OCR_PANEL.CONFIRM') }}
          </button>
          <button type="button" @click="confirmId = null">
            {{ t('OCR_PANEL.CANCEL') }}
          </button>
        </template>
        <button v-else type="button" @click="confirmId = row.id">
          {{ t('OCR_PANEL.REMOVE') }}
        </button>
      </div>
      <article v-if="result">
        <p>{{ t('OCR_PANEL.CONFIDENCE') }} {{ result.confidence }}</p>
        <pre class="whitespace-pre-wrap">{{ result.markdown }}</pre>
        <p v-for="(word, index) in result.words" :key="index">
          {{ t('OCR_PANEL.PAGE') }} {{ word.page }} {{ word.text }}
          {{ word.bbox.join(', ') }}
        </p>
      </article>
    </fieldset>
  </section>
</template>
