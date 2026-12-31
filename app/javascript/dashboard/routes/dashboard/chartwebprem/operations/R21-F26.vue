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
const path = 'email-edge/deliveries';
const conversation = ref('');
const message = ref('');
const deliveries = ref([]);
const warning = ref('');
const canSend = ref(false);
let submission;

function failure(error) {
  if ([401, 403].includes(error.status)) {
    deliveries.value = [];
    message.value = '';
    submission = null;
    canSend.value = false;
    return t('EMAIL_EDGE.DENIED');
  }
  if ([404, 409].includes(error.status)) {
    submission = null;
    return t('EMAIL_EDGE.CONFLICT');
  }
  return error.status === 400
    ? t('EMAIL_EDGE.INVALID')
    : t('EMAIL_EDGE.UNAVAILABLE');
}

function deliveryStatus(status) {
  if (status === 'delivered') return t('EMAIL_EDGE.DELIVERED');
  if (status === 'deferred') return t('EMAIL_EDGE.DEFERRED');
  return t('EMAIL_EDGE.QUEUED');
}

function sendOptions() {
  const body = {
    schema_version: 1,
    conversation_id: conversation.value,
    message_text: message.value.trim(),
  };
  const snapshot = JSON.stringify(body);
  if (submission?.snapshot !== snapshot) {
    submission = { snapshot, key: crypto.randomUUID() };
  }
  return { path, key: submission.key, method: 'POST', body };
}

function retryOptions(row) {
  return {
    path: path + '/' + row.id,
    method: 'PATCH',
    body: {
      schema_version: 1,
      expected_version: row.version,
      action_type: 'retry',
    },
  };
}

async function execute(action, row) {
  if (isPending.value) return;
  warning.value = '';
  try {
    await run(async signal => {
      const request = options =>
        configurationRequest({
          accountId: props.accountId,
          signal,
          ...options,
        });
      if (action) {
        const result = await request(
          action === 'send' ? sendOptions() : retryOptions(row)
        );
        if (signal.aborted) return;
        if (action === 'send') {
          message.value = '';
          submission = null;
        }
        if (result.recovery_required) warning.value = t('EMAIL_EDGE.RECOVERY');
      }
      const result = await request({ path });
      if (signal.aborted) return;
      deliveries.value = result.items;
      canSend.value = true;
    });
  } catch (error) {
    warning.value = failure(error);
  }
}
onMounted(() => execute());
</script>

<template>
  <section class="grid gap-3 p-4 border rounded-lg border-n-weak">
    <h3>{{ t('EMAIL_EDGE.TITLE') }}</h3>
    <p v-if="isPending" role="status">{{ t('EMAIL_EDGE.LOADING') }}</p>
    <p v-if="warning" role="alert">{{ warning }}</p>
    <button type="button" :disabled="isPending" @click="execute()">
      {{ t('EMAIL_EDGE.REFRESH') }}
    </button>
    <form v-if="canSend" class="grid gap-2" @submit.prevent="execute('send')">
      <label>
        {{ t('EMAIL_EDGE.CONVERSATION') }}
        <input
          v-model.number="conversation"
          type="number"
          required
          min="1"
          step="1"
          :disabled="isPending"
        />
      </label>
      <label>
        {{ t('EMAIL_EDGE.MESSAGE') }}
        <textarea
          v-model="message"
          required
          maxlength="32768"
          :disabled="isPending"
        />
      </label>
      <button type="submit" :disabled="isPending || !message.trim()">
        {{ t('EMAIL_EDGE.SEND') }}
      </button>
    </form>
    <p v-if="!isPending && !warning && !deliveries.length">
      {{ t('EMAIL_EDGE.EMPTY') }}
    </p>
    <article v-for="row in deliveries" :key="row.id" class="p-2 border-t">
      <p>
        {{
          t('EMAIL_EDGE.DETAILS', {
            number: row.conversation_id,
            domain: row.sender_domain,
            status: deliveryStatus(row.status),
          })
        }}
      </p>
      <p v-if="row.reply_count">
        {{ t('EMAIL_EDGE.REPLIES', { count: row.reply_count }) }}
      </p>
      <time :datetime="row.created_at">
        {{ new Date(row.created_at).toLocaleString() }}
      </time>
      <button
        v-if="row.status !== 'delivered'"
        type="button"
        :disabled="isPending"
        @click="execute('retry', row)"
      >
        {{ t('EMAIL_EDGE.RETRY') }}
      </button>
    </article>
  </section>
</template>
