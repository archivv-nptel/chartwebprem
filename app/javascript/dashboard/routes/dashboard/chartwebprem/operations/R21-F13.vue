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
const path = 'cloudevents-bridge/events';
const policy = ref('');
const state = ref(null);
const error = ref('');
let submission;

function failure(status) {
  if ([401, 403].includes(status)) {
    state.value = null;
    return t('WORKFLOW_DELIVERY.DENIED');
  }
  if ([400, 404].includes(status)) return t('WORKFLOW_DELIVERY.INVALID');
  if (status === 409) return t('WORKFLOW_DELIVERY.STALE');
  return t('WORKFLOW_DELIVERY.FAILED');
}

async function execute(action, item) {
  if (isPending.value) return;
  error.value = '';
  try {
    await run(async signal => {
      const request = args =>
        configurationRequest({ accountId: props.accountId, signal, ...args });
      if (action === 'create') {
        const body = { schema_version: 1, policy_id: policy.value };
        const snapshot = JSON.stringify(body);
        if (submission?.snapshot !== snapshot)
          submission = { snapshot, key: crypto.randomUUID() };
        await request({ path, method: 'POST', key: submission.key, body });
        submission = null;
      }
      if (item) {
        const body = { schema_version: 1, expected_version: item.attempts };
        await request({
          path: path + '/' + item.id + '/redrive',
          method: 'POST',
          body,
        });
      }
      if (signal.aborted) return;
      const data = await request({ path });
      if (!signal.aborted) state.value = data;
    });
  } catch (e) {
    error.value = failure(e.status);
  }
}
onMounted(() => execute());
</script>

<template>
  <section class="p-4 border rounded-lg border-n-weak">
    <h3>{{ t('WORKFLOW_DELIVERY.TITLE') }}</h3>
    <form
      v-if="state?.enabled"
      class="flex items-center gap-3"
      @submit.prevent="execute('create')"
    >
      <label>
        <span>{{ t('WORKFLOW_DELIVERY.POLICY') }}</span>
        <input v-model.number="policy" type="number" min="1" required />
      </label>
      <button class="text-n-blue-11" :disabled="isPending">
        {{ t('WORKFLOW_DELIVERY.QUEUE') }}
      </button>
    </form>
    <button :disabled="isPending" @click="execute()">
      {{ t('WORKFLOW_DELIVERY.RELOAD') }}
    </button>
    <p v-if="error" role="alert">{{ error }}</p>
    <p v-else-if="isPending" role="status">{{ t('WORKFLOW_DELIVERY.BUSY') }}</p>
    <p v-else-if="!state?.enabled">{{ t('WORKFLOW_DELIVERY.OFF') }}</p>
    <p v-else-if="!state.events.length">{{ t('WORKFLOW_DELIVERY.EMPTY') }}</p>
    <div
      v-for="item in state?.events"
      :key="item.id"
      class="flex flex-wrap gap-3 py-2"
    >
      <span>{{ item.subject }}</span>
      <code>{{ item.id }}</code>
      <span>{{ item.status }}</span>
      <span>{{
        t('WORKFLOW_DELIVERY.ATTEMPTS', { count: item.attempts })
      }}</span>
      <button
        v-if="state.enabled && item.status === 'dead'"
        :disabled="isPending"
        @click="execute('retry', item)"
      >
        {{ t('WORKFLOW_DELIVERY.RETRY') }}
      </button>
    </div>
  </section>
</template>
