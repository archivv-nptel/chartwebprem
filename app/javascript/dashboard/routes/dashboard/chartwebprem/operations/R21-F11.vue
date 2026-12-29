<script setup>
import { computed, onMounted, ref } from 'vue';
import { useI18n } from 'vue-i18n';
import { useAbortableRequest } from 'dashboard/composables/useAbortableRequest';
import { configurationRequest } from '../configuration';

const props = defineProps({
  accountId: { type: [Number, String], required: true },
});
const { t } = useI18n();
const { run, isPending } = useAbortableRequest();
const path = 'telemetry-slo/windows';
const data = ref(null);
const error = ref('');
const message = ref('');
const counts = computed(() => ({
  pending: 0,
  sending: 0,
  delivered: 0,
  failed: 0,
  corrupt: 0,
  ...data.value?.delivery,
}));
async function refresh(retry = false) {
  if (isPending.value) return;
  error.value = '';
  message.value = '';
  try {
    await run(async signal => {
      const options = { accountId: props.accountId, signal };
      if (retry) {
        const receipt = await configurationRequest({
          ...options,
          path: path + '/retry',
          method: 'POST',
          body: { schema_version: 1 },
        });
        if (signal.aborted) return;
        message.value = t('R07_DELIVERY.SAVED', { count: receipt.requeued });
      }
      const result = await configurationRequest({ ...options, path });
      if (!signal.aborted) data.value = result;
    });
  } catch (e) {
    data.value = null;
    error.value = [401, 403].includes(e.status)
      ? t('R07_DELIVERY.DENIED')
      : t('R07_DELIVERY.FAILURE');
  }
}
onMounted(() => refresh());
</script>

<template>
  <section
    class="mb-6 grid gap-3 rounded-xl border border-n-weak bg-n-solid-1 p-4"
    :aria-busy="isPending"
  >
    <h3 class="font-semibold">{{ t('R07_DELIVERY.TITLE') }}</h3>
    <div class="flex gap-4">
      <button
        type="button"
        class="underline"
        :disabled="isPending"
        @click="refresh()"
      >
        {{ t('R07_DELIVERY.LOAD') }}
      </button>
      <button
        v-if="data?.enabled && counts.failed"
        type="button"
        class="underline"
        :disabled="isPending"
        @click="refresh(true)"
      >
        {{ t('R07_DELIVERY.RETRY') }}
      </button>
    </div>
    <p v-if="isPending" role="status">{{ t('R07_DELIVERY.PENDING') }}</p>
    <p v-if="error" role="alert">{{ error }}</p>
    <p v-if="message" role="status">{{ message }}</p>
    <template v-if="data">
      <p>
        {{
          data.enabled ? t('R07_DELIVERY.ENABLED') : t('R07_DELIVERY.DISABLED')
        }}
      </p>
      <p>
        {{
          t('R07_DELIVERY.SUMMARY', {
            queued: data.queued,
            overflow: data.overflow,
          })
        }}
      </p>
      <p>{{ t('R07_DELIVERY.TOTALS', counts) }}</p>
      <p v-if="counts.corrupt" role="alert">{{ t('R07_DELIVERY.REVIEW') }}</p>
      <h4 class="font-semibold">{{ t('R07_DELIVERY.WINDOWS') }}</h4>
      <p v-if="!data.windows.length">{{ t('R07_DELIVERY.EMPTY') }}</p>
      <ul v-else class="divide-y divide-n-weak">
        <li v-for="row in data.windows" :key="row.id" class="py-2">
          {{
            t('R07_DELIVERY.SUMMARY_WINDOW', {
              name: row.payload.service_name,
              count: row.payload.total_traces,
              burn: row.payload.burn_rate,
            })
          }}
          <strong v-if="row.payload.slo_alert" class="text-n-ruby-11">{{
            t('R07_DELIVERY.ALERT')
          }}</strong>
        </li>
      </ul>
    </template>
  </section>
</template>
