<script setup>
import { onScopeDispose, ref, watch } from 'vue';
import { useI18n } from 'vue-i18n';
import { useAbortableRequest } from 'dashboard/composables/useAbortableRequest';
import { emitter } from 'shared/helpers/mitt';
import { BUS_EVENTS } from 'shared/constants/busEvents';
import { configurationRequest } from './configuration';

const props = defineProps({
  accountId: { type: [Number, String], required: true },
  feature: { type: Object, required: true },
  item: { type: Object, required: true },
});
const { t } = useI18n();
const { run, isPending } = useAbortableRequest();
const alerts = ref([]);
const error = ref(false);
const hidden = ref(false);
let timer;
async function load(id) {
  clearTimeout(timer);
  error.value = false;
  hidden.value = false;
  const path = [props.feature.path, props.item.id, 'alerts'].join('/');
  const accountId = props.accountId;
  try {
    const data = await run(async signal => {
      if (id) {
        await configurationRequest({
          signal,
          accountId,
          path: [path, id, 'acknowledge'].join('/'),
          method: 'POST',
        });
      }
      return configurationRequest({ signal, accountId, path });
    });
    if (!data) return;
    alerts.value = data.alerts;
    const first = data.alerts[0];
    if (first) {
      const until = new Date(first.deadline).getTime() - Date.now();
      timer = setTimeout(() => load(), Math.max(1000, until + 100));
    }
  } catch (e) {
    alerts.value = [];
    hidden.value = [401, 403, 404].includes(e.status);
    error.value = !hidden.value;
  }
}
function invalidate(event) {
  if (
    !event ||
    (String(event.account_id) === String(props.accountId) &&
      event.configuration_id === props.item.id)
  ) {
    load();
  }
}
watch(
  () => [props.accountId, props.item.id, props.item.version],
  () => {
    alerts.value = [];
    load();
  },
  { immediate: true, flush: 'sync' }
);
emitter.on('chartwebprem.sla_risk', invalidate);
emitter.on(BUS_EVENTS.WEBSOCKET_RECONNECT, invalidate);
onScopeDispose(() => {
  clearTimeout(timer);
  emitter.off('chartwebprem.sla_risk', invalidate);
  emitter.off(BUS_EVENTS.WEBSOCKET_RECONNECT, invalidate);
});
</script>

<template>
  <section v-show="!hidden" class="w-full rounded-lg border border-n-weak p-3">
    <h3 class="font-medium">{{ t('CW_CONFIG.ALERTS') }}</h3>
    <p v-if="error" role="alert">{{ t('CW_CONFIG.ERROR') }}</p>
    <p v-else-if="isPending" role="status">{{ t('CW_CONFIG.LOADING') }}</p>
    <p v-else-if="!alerts.length">{{ t('CW_CONFIG.NO_ALERTS') }}</p>
    <div v-for="row in alerts" :key="row.id" class="flex gap-3 py-2">
      <a
        class="text-n-blue-11 underline"
        :href="
          '/app/accounts/' + accountId + '/conversations/' + row.conversation_id
        "
      >
        {{ t('CW_CONFIG.TICKET') }} {{ row.conversation_id }}
      </a>
      <time :datetime="row.deadline">{{
        new Date(row.deadline).toLocaleString()
      }}</time>
      <button type="button" :disabled="isPending" @click="load(row.id)">
        {{ t('CW_CONFIG.ACKNOWLEDGE') }}
      </button>
    </div>
    <button type="button" :disabled="isPending" @click="load()">
      {{ t('CW_CONFIG.REFRESH_ALERTS') }}
    </button>
  </section>
</template>
