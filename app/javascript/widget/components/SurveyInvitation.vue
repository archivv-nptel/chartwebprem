<script setup>
import { ref, onMounted, onBeforeUnmount } from 'vue';
import { API } from 'widget/helpers/axios';

const state = ref(null);
const kind = ref('csat');
const busy = ref(false);
const error = ref(false);
const controller = new AbortController();
const url = '/api/v1/widget/survey_invitation' + window.location.search;

async function update(accepted) {
  if (busy.value) return;
  busy.value = true;
  error.value = false;
  const signal = controller.signal;
  try {
    if (accepted === undefined) {
      state.value = (await API.get(url, { signal })).data;
    } else {
      const conversation = state.value.conversation_id;
      const body = {
        schema_version: 1,
        conversation_id: conversation,
        survey_type: state.value.survey_type || kind.value,
        accepted,
      };
      const headers = { 'Idempotency-Key': crypto.randomUUID() };
      const { data } = await API.post(url, body, { headers, signal });
      state.value = { ...data, conversation_id: conversation };
    }
  } catch (e) {
    if ([401, 403, 404].includes(e.response?.status)) state.value = null;
    else if (state.value && !signal.aborted) error.value = true;
  } finally {
    busy.value = false;
  }
}
onMounted(() => update());
onBeforeUnmount(() => controller.abort());
</script>

<template>
  <div>
    <div
      v-if="state"
      class="px-5 py-2 text-sm text-n-slate-12"
      :aria-busy="busy"
    >
      <div v-if="error" role="alert">
        {{ $t('RESOLUTION_SURVEY.UNKNOWN') }}
        <button type="button" class="underline" @click="update()">
          {{ $t('RESOLUTION_SURVEY.REFRESH') }}
        </button>
      </div>
      <fieldset v-else-if="state.status === 'available'" :disabled="busy">
        <legend>
          {{ $t('RESOLUTION_SURVEY.ASK') }}
        </legend>
        <select
          v-model="kind"
          :aria-label="$t('RESOLUTION_SURVEY.TYPE')"
          class="my-1"
        >
          <option value="csat">{{ $t('RESOLUTION_SURVEY.CSAT') }}</option>
          <option value="nps">{{ $t('RESOLUTION_SURVEY.NPS') }}</option>
        </select>
        <div class="flex gap-4">
          <button
            type="button"
            class="font-semibold underline"
            @click="update(true)"
          >
            {{ $t('RESOLUTION_SURVEY.ACCEPT') }}
          </button>
          <button type="button" class="underline" @click="update(false)">
            {{ $t('RESOLUTION_SURVEY.DECLINE') }}
          </button>
        </div>
      </fieldset>
      <div v-else aria-live="polite">
        {{ $t('RESOLUTION_SURVEY.STATUS', { status: state.status }) }}
        <button
          v-if="['pending', 'consented'].includes(state.status)"
          type="button"
          class="underline"
          :disabled="busy"
          @click="update(false)"
        >
          {{ $t('RESOLUTION_SURVEY.WITHDRAW') }}
        </button>
      </div>
    </div>
  </div>
</template>
