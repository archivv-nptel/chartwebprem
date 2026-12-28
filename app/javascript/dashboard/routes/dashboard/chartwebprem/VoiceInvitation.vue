<script setup>
import LiveSession from 'shared/components/LiveSession.vue';
import { useAccount } from 'dashboard/composables/useAccount';
import { useAdmin } from 'dashboard/composables/useAdmin';
import { configurationRequest } from './configuration';

const props = defineProps({
  conversationId: { type: [Number, String], required: true },
});
const { accountId } = useAccount();
const { isAdmin } = useAdmin();
function send(event, current, mode, key, signal) {
  const base = 'voice-escalation/sessions';
  const request = { accountId: accountId.value, signal };
  if (event === 'refresh') {
    return configurationRequest({
      ...request,
      path: base + '/conversations/' + Number(props.conversationId),
    });
  }
  const body = { schema_version: 1 };
  if (event === 'create') {
    return configurationRequest({
      ...request,
      path: base,
      method: 'POST',
      key,
      body: { ...body, conversation_id: Number(props.conversationId), mode },
    });
  }
  if (event === 'stop') body.expected_version = current.version;
  return configurationRequest({
    ...request,
    path: [base, current.id, event].join('/'),
    method: 'POST',
    body,
  });
}
</script>

<template>
  <div>
    <LiveSession
      v-if="isAdmin"
      :key="accountId + '-' + conversationId"
      host
      :send="send"
    />
  </div>
</template>
