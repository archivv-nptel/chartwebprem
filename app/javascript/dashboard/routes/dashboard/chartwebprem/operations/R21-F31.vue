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

const path = 'sovereign-bundle/releases';
const receipts = ref({});
const selected = ref(null);
function resetDetail() {
  selected.value = null;
  receipts.value = {};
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
    const result = await configurationRequest({
      accountId: props.accountId,
      path,
      signal: active.signal,
      ...options,
    });
    active.signal.throwIfAborted();
    return result;
  };
  try {
    await operation(send);
  } catch (e) {
    if (active.signal.aborted) return;
    error.value = t('AIRGAP_PANEL.FAILED');
    if (e.status === 409) error.value = t('AIRGAP_PANEL.STALE');
    if ([401, 403, 404].includes(e.status)) {
      clear();
      error.value = t('AIRGAP_PANEL.DENIED');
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

function register() {
  request(async send => {
    const manifest = JSON.parse(input.value);
    if (retry?.text !== input.value)
      retry = { text: input.value, key: crypto.randomUUID() };
    const row = await send({
      method: 'POST',
      body: { schema_version: 1, manifest },
      key: retry.key,
    });
    rows.value = [row, ...rows.value.filter(item => item.id !== row.id)];
    input.value = '';
    retry = null;
  });
}
function change(row, action) {
  request(async send => {
    const body = { schema_version: 1, expected_version: row.version };
    if (action === 'receipt') body.receipt = JSON.parse(receipts.value[row.id]);
    else if (action !== 'discard') body.action_name = action;
    const updated = await send({
      method: action === 'discard' ? 'DELETE' : 'PATCH',
      path: path + '/' + row.id,
      body,
    });
    rows.value = rows.value.filter(item => item.id !== row.id);
    if (updated) rows.value.unshift(updated);
    delete receipts.value[row.id];
    selected.value = null;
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
    <h3>{{ t('AIRGAP_PANEL.TITLE') }}</h3>
    <p v-if="error" role="alert">{{ error }}</p>
    <p v-if="busy" role="status">{{ t('AIRGAP_PANEL.BUSY') }}</p>
    <button type="button" :disabled="busy" @click="refresh">
      {{ t('AIRGAP_PANEL.REFRESH') }}
    </button>
    <p v-if="!busy && !error && !rows.length">{{ t('AIRGAP_PANEL.EMPTY') }}</p>
    <fieldset :disabled="busy" class="flex flex-col gap-3">
      <form @submit.prevent="register">
        <label for="release">{{ t('AIRGAP_PANEL.MANIFEST') }}</label>
        <textarea id="release" v-model="input" required />
        <button type="submit">{{ t('AIRGAP_PANEL.SUBMIT') }}</button>
      </form>
      <article v-for="row in rows" :key="row.id" class="flex flex-col gap-2">
        <strong>{{ row.release.version }} {{ row.stage }}</strong>
        <p v-if="row.elapsed_ms">
          {{ t('AIRGAP_PANEL.TIME') }} {{ row.elapsed_ms }}
        </p>
        <form v-if="row.plan" @submit.prevent="change(row, 'receipt')">
          <p>{{ t('AIRGAP_PANEL.PLAN') }}</p>
          <pre class="whitespace-pre-wrap break-all">{{
            JSON.stringify(row.plan)
          }}</pre>
          <textarea
            v-model="receipts[row.id]"
            :aria-label="t('AIRGAP_PANEL.RECEIPT')"
            required
          />

          <button type="submit">{{ t('AIRGAP_PANEL.SUBMIT_RECEIPT') }}</button>
        </form>
        <template v-else-if="selected?.id === row.id">
          <button type="button" @click="change(row, selected.action)">
            {{ t('AIRGAP_PANEL.CONFIRM') }}
          </button>
          <button type="button" @click="selected = null">
            {{ t('AIRGAP_PANEL.CANCEL') }}
          </button>
        </template>
        <template v-else>
          <button
            v-if="row.stage !== 'applied'"
            type="button"
            @click="selected = { id: row.id, action: 'apply' }"
          >
            {{ t('AIRGAP_PANEL.APPLY') }}
          </button>
          <button
            v-if="row.stage === 'applied'"
            type="button"
            @click="selected = { id: row.id, action: 'rollback' }"
          >
            {{ t('AIRGAP_PANEL.ROLLBACK') }}
          </button>
          <button
            v-if="row.stage === 'verified'"
            type="button"
            @click="selected = { id: row.id, action: 'discard' }"
          >
            {{ t('AIRGAP_PANEL.REMOVE') }}
          </button>
        </template>
      </article>
    </fieldset>
  </section>
</template>
