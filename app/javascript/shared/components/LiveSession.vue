<script setup>
import { ref, computed, onScopeDispose } from 'vue';
import { useI18n } from 'vue-i18n';

const props = defineProps({
  host: { type: Boolean, default: false },
  send: { type: Function, required: true },
});
const { t } = useI18n();
const current = ref(null);
const busy = ref(false);
const notice = ref('');
const selection = ref('voice');
const modes = computed(() => ({
  voice: t('VOICE_SESSION.VOICE'),
  screen_share: t('VOICE_SESSION.SCREEN'),
  voice_and_screen: t('VOICE_SESSION.BOTH'),
}));
const phase = computed(() => current.value?.phase);
const available = computed(() =>
  ['awaiting_consent', 'authorized', 'ready'].includes(phase.value)
);
const status = computed(() => {
  if (phase.value === 'awaiting_consent') return t('VOICE_SESSION.PENDING');
  if (phase.value === 'authorized') return t('VOICE_SESSION.AUTHORIZED');
  if (phase.value === 'ready') return t('VOICE_SESSION.READY');
  return t('VOICE_SESSION.ENDED');
});
const errors = computed(() => ({
  401: t('VOICE_SESSION.DENIED'),
  403: t('VOICE_SESSION.DENIED'),
  404: t('VOICE_SESSION.MISSING'),
  409: t('VOICE_SESSION.CONFLICT'),
}));
let timer;
let controller;
let requestKey;

async function perform(event) {
  if (busy.value) return;
  busy.value = true;
  notice.value = '';
  controller = new AbortController();
  const { signal } = controller;
  try {
    if (event === 'create') requestKey ||= crypto.randomUUID();
    const result = await props.send(
      event,
      current.value,
      selection.value,
      requestKey,
      signal
    );
    if (signal.aborted) return;
    if (event === 'join') {
      const target = new URL(result.url);
      if (target.protocol !== 'https:') throw new Error('Invalid media origin');
      window.location.assign(target.href);
      return;
    }
    requestKey = null;
    clearTimeout(timer);
    current.value = result;
    if (available.value) {
      timer = setTimeout(
        () => {
          current.value = { ...result, phase: 'expired' };
        },
        Math.max(0, result.expires_at * 1000 - Date.now())
      );
    }
  } catch (error) {
    if (signal.aborted) return;
    const code = error.response?.status || error.status;
    if (errors.value[code]) {
      current.value = null;
      clearTimeout(timer);
      requestKey = null;
    }
    notice.value = errors.value[code] || t('VOICE_SESSION.ERROR');
  } finally {
    busy.value = false;
  }
}
onScopeDispose(() => {
  clearTimeout(timer);
  controller?.abort();
});
</script>

<template>
  <details class="p-3 text-sm" :aria-busy="busy">
    <summary class="cursor-pointer font-medium">
      {{ t('VOICE_SESSION.TITLE') }}
    </summary>
    <p v-if="notice" role="alert">{{ notice }}</p>
    <p v-if="busy" role="status">{{ t('VOICE_SESSION.BUSY') }}</p>
    <p v-else-if="current" role="status">
      <strong>{{ modes[current.mode] }}</strong> <span>{{ status }}</span>
    </p>
    <fieldset :disabled="busy" class="flex flex-wrap gap-3 mt-2">
      <template v-if="host && !available">
        <label>
          {{ t('VOICE_SESSION.MODE') }}
          <select v-model="selection" @change="requestKey = null">
            <option v-for="(label, mode) in modes" :key="mode" :value="mode">
              {{ label }}
            </option>
          </select>
        </label>
        <button type="button" class="underline" @click="perform('create')">
          {{ t('VOICE_SESSION.START') }}
        </button>
      </template>
      <button type="button" class="underline" @click="perform('refresh')">
        {{ current ? t('VOICE_SESSION.REFRESH') : t('VOICE_SESSION.CHECK') }}
      </button>
      <template v-if="!host && phase === 'awaiting_consent'">
        <p>{{ t('VOICE_SESSION.CONSENT') }}</p>
        <button type="button" class="underline" @click="perform('accept')">
          {{ t('VOICE_SESSION.ALLOW') }}
        </button>
        <button type="button" class="underline" @click="perform('decline')">
          {{ t('VOICE_SESSION.DECLINE') }}
        </button>
      </template>
      <button
        v-if="phase === 'ready'"
        type="button"
        class="underline"
        @click="perform('join')"
      >
        {{ t('VOICE_SESSION.JOIN') }}
      </button>
      <button
        v-if="available && (host || phase !== 'awaiting_consent')"
        type="button"
        class="underline"
        @click="perform('stop')"
      >
        {{ t('VOICE_SESSION.STOP') }}
      </button>
    </fieldset>
  </details>
</template>
