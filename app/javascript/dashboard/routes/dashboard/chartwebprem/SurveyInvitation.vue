<script setup>
import { useI18n } from 'vue-i18n';
import { ref, watch } from 'vue';
import { useAbortableRequest } from 'dashboard/composables/useAbortableRequest';
import { useAccount } from 'dashboard/composables/useAccount';
import { useAdmin } from 'dashboard/composables/useAdmin';
import { configurationRequest } from './configuration';

const props = defineProps({
  conversationId: { type: [Number, String], required: true },
});
const { t } = useI18n();
const { isAdmin } = useAdmin();
const { accountId } = useAccount();
const { run, abort, isPending } = useAbortableRequest();
const invitation = ref(null);
const message = ref('');
const expanded = ref(false);
const path = 'csat-nps/invitations/';
watch([accountId, () => props.conversationId, isAdmin], () => {
  abort();
  invitation.value = null;
  message.value = '';
  expanded.value = false;
});

async function refresh(retry = false) {
  if (isPending.value || !isAdmin.value) return;
  message.value = '';
  try {
    const data = await run(async signal => {
      const options = { accountId: accountId.value, signal };
      if (retry) {
        await configurationRequest({
          ...options,
          method: 'POST',
          path: path + invitation.value.id + '/retry',
          body: { schema_version: 1 },
        });
      }
      return configurationRequest({
        ...options,
        path: path + 'conversations/' + Number(props.conversationId),
      });
    });
    if (data) invitation.value = data;
  } catch (e) {
    invitation.value = null;
    if (e.status === 404) message.value = t('RESOLUTION_SURVEY.EMPTY');
    else if ([401, 403].includes(e.status))
      message.value = t('RESOLUTION_SURVEY.DENIED');
    else if (e.status === 409) message.value = t('RESOLUTION_SURVEY.CONFLICT');
    else message.value = t('RESOLUTION_SURVEY.ERROR');
  }
}
function toggle(event) {
  expanded.value = event.target.open;
  if (expanded.value) refresh();
}
</script>

<template>
  <div>
    <details
      v-if="isAdmin"
      :open="expanded"
      class="p-3 text-sm text-n-slate-12"
      @toggle="toggle"
    >
      <summary class="cursor-pointer font-medium">
        {{ $t('RESOLUTION_SURVEY.TITLE') }}
      </summary>
      <div class="mt-2" aria-live="polite">
        <p v-if="isPending">{{ $t('RESOLUTION_SURVEY.LOADING') }}</p>
        <p v-else-if="message">{{ message }}</p>
        <p v-else-if="invitation">
          {{
            $t('RESOLUTION_SURVEY.TRIED', {
              kind: invitation.survey_type.toUpperCase(),
              status: invitation.status,
              count: invitation.attempts,
            })
          }}
        </p>
      </div>
      <div class="flex gap-4">
        <button
          type="button"
          class="underline"
          :disabled="isPending"
          @click="refresh()"
        >
          {{ $t('RESOLUTION_SURVEY.REFRESH') }}
        </button>
        <button
          v-if="invitation?.status === 'failed'"
          type="button"
          class="underline"
          :disabled="isPending"
          @click="refresh(true)"
        >
          {{ $t('RESOLUTION_SURVEY.RETRY') }}
        </button>
      </div>
    </details>
  </div>
</template>
