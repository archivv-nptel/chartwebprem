<script setup>
import { ref, watch } from 'vue';
import { useI18n } from 'vue-i18n';
import { useAbortableRequest } from 'dashboard/composables/useAbortableRequest';
import Button from 'dashboard/components-next/button/Button.vue';
import { configurationRequest } from './configuration';

const props = defineProps({
  item: { type: Object, required: true },
  feature: { type: Object, required: true },
  accountId: { type: [String, Number], required: true },
});
const { t } = useI18n();
const { run, abort, isPending } = useAbortableRequest();
const number = ref('');
const result = ref(null);
const error = ref('');
const confirm = ref(false);
let key;

function clear() {
  abort();
  confirm.value = false;
  key = null;
  error.value = '';
  result.value = null;
}
watch(
  () => [props.accountId, props.item.id, props.item.version, props.feature.id],
  () => {
    clear();
    number.value = '';
  },
  { flush: 'sync' }
);

async function submit() {
  if (isPending.value) return;
  const id = Number(number.value);
  if (!Number.isInteger(id) || id < 1 || id > 2147483647) {
    error.value = t('CW_CONFIG.TICKET_INVALID');
    return;
  }
  if (!confirm.value) {
    confirm.value = true;
    return;
  }
  key ||= crypto.randomUUID();
  error.value = '';
  try {
    const receipt = await run(signal =>
      configurationRequest({
        signal,
        accountId: props.accountId,
        method: 'POST',
        key,
        path: props.feature.path + '/' + props.item.id + '/operations',
        body: { conversation_id: id, expected_version: props.item.version },
      })
    );
    if (receipt) {
      result.value = receipt;
      confirm.value = false;
    }
  } catch (e) {
    if ([401, 403, 404].includes(e.status)) error.value = t('CW_CONFIG.DENIED');
    else if (e.status === 409) error.value = t('CW_CONFIG.OPERATION_CONFLICT');
    else if (e.status === 400) error.value = t('CW_CONFIG.TICKET_INVALID');
    else error.value = t('CW_CONFIG.OPERATION_RETRY');
  }
}
</script>

<template>
  <form
    class="w-full rounded-lg border border-n-weak p-3"
    @submit.prevent="submit"
  >
    <label>
      {{ t('CW_CONFIG.TICKET') }}
      <input
        v-model="number"
        type="number"
        min="1"
        max="2147483647"
        required
        :disabled="isPending"
        @input="clear"
      />
    </label>
    <Button
      v-if="!result"
      type="submit"
      :disabled="isPending"
      :label="
        confirm
          ? t('CW_CONFIG.APPLY', { name: feature.label })
          : t('CW_CONFIG.CHECK')
      "
    />
    <Button
      v-if="result || confirm"
      type="button"
      :disabled="isPending"
      :label="t('CW_CONFIG.RESET')"
      @click="clear"
    />
    <p v-if="confirm" role="status">
      {{ t('CW_CONFIG.CONFIRM_TICKET', { name: feature.label, number }) }}
    </p>
    <p v-if="isPending" role="status">{{ t('CW_CONFIG.PROCESSING') }}</p>
    <p v-if="error" role="alert">{{ error }}</p>
    <pre v-if="result" role="status" class="whitespace-pre-wrap break-words">{{
      JSON.stringify(result, null, 2)
    }}</pre>
  </form>
</template>
