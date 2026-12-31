<script setup>
import { ref, watch, onBeforeUnmount } from 'vue';
import { useI18n } from 'vue-i18n';
import { useAbortableRequest } from 'dashboard/composables/useAbortableRequest';
import { configurationRequest } from '../configuration';
import { createDraftSession } from '../draftSession';

const props = defineProps({
  accountId: { type: [Number, String], required: true },
  conversationId: { type: [String, Number], default: null },
});
const emit = defineEmits(['useDraft']);
const { t } = useI18n();
const { run, abort, isPending } = useAbortableRequest();
const selected = ref('');
const value = ref('');
const editors = ref(0);
const status = ref('');
const notice = ref('');
const review = ref(null);
const joined = ref(false);
let session;
let version = 0;
let generation = 0;

function reset() {
  review.value = null;
  generation += 1;
  abort();
  session?.destroy();
  session = null;
  value.value = '';
  version = 0;
  status.value = '';
  editors.value = 0;
  notice.value = '';
  joined.value = false;
}

function state(next) {
  if (next === 'denied') {
    reset();
    notice.value = t('COEDIT.DENIED');
  } else status.value = next;
}

async function request(save = false) {
  const id = String(props.conversationId || selected.value);
  if (isPending.value || !/^[1-9]\d{0,9}$/.test(id)) return;
  const epoch = generation;
  notice.value = '';
  const path = 'crdt-collab/drafts/' + id + (save ? '/checkpoint' : '/session');
  try {
    const body = { schema_version: 1 };
    if (save) {
      body.version = version;
      body.checkpoint = session.checkpoint();
    }
    const result = await run(signal =>
      configurationRequest({
        accountId: props.accountId,
        method: save ? 'PUT' : 'POST',
        body,
        signal,
        path,
      })
    );
    if (!result || epoch !== generation) return;
    version = result.version;
    if (save) {
      notice.value = t('COEDIT.SAVED');
      return;
    }
    session ||= createDraftSession(
      text => {
        value.value = text;
      },
      next => {
        if (epoch === generation) state(next);
      },
      count => {
        editors.value = count;
      }
    );
    session.connect(result);
    joined.value = true;
  } catch (error) {
    if (epoch !== generation) return;
    if ([401, 403, 404].includes(error.status)) {
      state('denied');
      return;
    }
    notice.value =
      error.status === 409 ? t('COEDIT.CONFLICT') : t('COEDIT.UNAVAILABLE');
  }
}

function copyToReply() {
  if (status.value === 'live' && value.value && review.value === value.value) {
    emit('useDraft', value.value);
    reset();
  }
}

watch(
  () => [props.accountId, props.conversationId],
  () => {
    reset();
    selected.value = '';
  },
  { flush: 'sync' }
);
onBeforeUnmount(reset);
</script>

<template>
  <section class="flex flex-col gap-2 p-2" :aria-busy="isPending">
    <label v-if="!conversationId">
      {{ t('COEDIT.NUMBER') }}
      <input
        v-model="selected"
        inputmode="numeric"
        :disabled="joined || isPending"
      />
    </label>
    <p v-if="notice" role="status">{{ notice }}</p>
    <button
      v-if="!joined || status === 'offline' || notice"
      class="self-start text-n-brand"
      :disabled="isPending || (!conversationId && !selected)"
      @click="request()"
    >
      {{ joined ? t('COEDIT.RECONNECT') : t('COEDIT.JOIN') }}
    </button>
    <template v-if="joined">
      <p role="status">
        {{
          status === 'live'
            ? t('COEDIT.ONLINE', { count: editors })
            : status === 'connecting'
              ? t('COEDIT.CONNECTING')
              : t('COEDIT.OFFLINE')
        }}
      </p>
      <textarea
        :value="value"
        :aria-label="t('COEDIT.DRAFT')"
        maxlength="32000"
        rows="4"
        @input="session.edit($event.target.value)"
      />
      <div v-if="review !== null" role="group" class="flex flex-col gap-1">
        <p>{{ t('COEDIT.CONFIRM') }}</p>
        <blockquote class="whitespace-pre-wrap">{{ review }}</blockquote>
        <p v-if="review !== value" role="alert">{{ t('COEDIT.CHANGED') }}</p>
        <button
          :disabled="review !== value || status !== 'live'"
          @click="copyToReply"
        >
          {{ t('COEDIT.ACCEPT') }}
        </button>
        <button @click="review = null">{{ t('COEDIT.CANCEL') }}</button>
      </div>
      <div class="flex flex-wrap gap-3">
        <button :disabled="isPending" @click="request(true)">
          {{ t('COEDIT.SAVE') }}
        </button>
        <button
          v-if="conversationId"
          :disabled="!value || status !== 'live'"
          @click="review = value"
        >
          {{ t('COEDIT.COPY') }}
        </button>
        <button @click="reset">{{ t('COEDIT.LEAVE') }}</button>
      </div>
    </template>
  </section>
</template>
