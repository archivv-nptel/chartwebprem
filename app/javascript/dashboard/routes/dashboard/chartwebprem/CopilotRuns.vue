<script setup>
import { ref, watch, onScopeDispose } from 'vue';
import { useI18n } from 'vue-i18n';
import { useAccount } from 'dashboard/composables/useAccount';
import { useAbortableRequest } from 'dashboard/composables/useAbortableRequest';
import Button from 'dashboard/components-next/button/Button.vue';
import { configurationRequest } from './configuration';

const { accountId } = useAccount();
const { t } = useI18n();
const { run, abort, isPending } = useAbortableRequest();
const conversation = ref('');
const snapshot = ref(null);
const notice = ref('');
const retryable = ref(false);
const active = ref(false);
let timer;
let submission;

function reset() {
  clearTimeout(timer);
  abort();
  submission = null;
  snapshot.value = null;
  active.value = false;
  retryable.value = false;
  notice.value = '';
}
watch(
  accountId,
  () => {
    reset();
    conversation.value = '';
  },
  { flush: 'sync' }
);
onScopeDispose(reset);

function display(data, current, id) {
  const labels = {
    running: t('CW_COPILOT.RUNNING'),
    queued: t('CW_COPILOT.QUEUED'),
    failed: t('CW_COPILOT.FAILED'),
    degraded: t('CW_COPILOT.DEGRADED'),
    completed: t('CW_COPILOT.COMPLETED'),
  };
  if (
    !Number.isSafeInteger(data.id) ||
    data.id <= 0 ||
    data.conversation_id !== current.body.conversation_id ||
    (id && id !== data.id) ||
    !Object.prototype.hasOwnProperty.call(labels, data.status)
  ) {
    throw new Error('Unexpected run response');
  }
  snapshot.value = data;
  notice.value = labels[data.status];
  active.value = ['running', 'queued'].includes(data.status);
}

async function refresh() {
  const current = submission;
  if (!current || isPending.value) return;
  active.value = true;
  retryable.value = false;
  if (!snapshot.value) notice.value = t('CW_COPILOT.LOADING');
  const id = snapshot.value?.id;
  const request = id ? { path: 'copilot/runs/' + id } : current;
  try {
    const data = await run(signal =>
      configurationRequest({ ...request, accountId: accountId.value, signal })
    );
    if (current !== submission) return;
    display(data, current, id);
    if (active.value) {
      if (Date.now() < current.until) timer = setTimeout(refresh, 2000);
      else retryable.value = true;
    }
  } catch (error) {
    if (current !== submission) return;
    retryable.value =
      !error.status || error.status === 429 || error.status >= 500;
    active.value = retryable.value;
    if (!retryable.value) snapshot.value = null;
    notice.value = retryable.value
      ? t('CW_COPILOT.UNAVAILABLE')
      : t('CW_COPILOT.DENIED');
  }
}

function start() {
  if (active.value) return;
  reset();
  const id = Number(conversation.value);
  if (!Number.isInteger(id) || id < 1 || id > 2147483647) {
    notice.value = t('CW_COPILOT.INVALID');
    return;
  }
  submission = {
    path: 'copilot/runs',
    method: 'POST',
    key: crypto.randomUUID(),
    body: {
      version: 'internal.core.v1',
      conversation_id: id,
      tasks: { summarize: [], reply_suggestion: ['summarize'] },
    },
    until: Date.now() + 120000,
  };
  refresh();
}
</script>

<template>
  <section class="flex-1 overflow-y-auto p-6 text-n-slate-12">
    <h1 class="text-xl font-semibold">{{ t('CW_COPILOT.TITLE') }}</h1>
    <p class="text-sm text-n-slate-11">{{ t('CW_COPILOT.HELP') }}</p>
    <form class="my-4 max-w-md" @submit.prevent="start">
      <label>
        {{ t('CW_COPILOT.ID') }}
        <input
          v-model="conversation"
          type="number"
          min="1"
          max="2147483647"
          required
          :disabled="active"
          @input="reset"
        />
      </label>
      <Button
        type="submit"
        :disabled="active"
        :label="t('CW_COPILOT.SUBMIT')"
      />
    </form>
    <p role="status">{{ notice || t('CW_COPILOT.EMPTY') }}</p>
    <Button v-if="retryable" :label="t('CW_COPILOT.RETRY')" @click="refresh" />
    <div v-for="step in snapshot?.checkpoints" :key="step.id">
      <article
        v-if="step.message"
        class="mt-4 max-w-3xl whitespace-pre-wrap break-words"
      >
        <h2 class="font-medium">
          {{
            step.task === 'summarize'
              ? t('CW_COPILOT.SUMMARY')
              : t('CW_COPILOT.DRAFT')
          }}
        </h2>
        <p>{{ step.message }}</p>
      </article>
    </div>
  </section>
</template>
