<script setup>
import { onBeforeUnmount, ref, onMounted } from 'vue';
import { useI18n } from 'vue-i18n';
import { configurationRequest } from '../configuration';
import { playVoice } from '../voicePlayback';

const props = defineProps({
  accountId: { type: [String, Number], required: true },
});
const { t } = useI18n();
const locales = ['en-US', 'es-ES', 'fr-FR', 'de-DE', 'ja-JP', 'hi-IN'];
const locale = ref('en-US');
const text = ref('');
const rows = ref([]);
const busy = ref(false);
const error = ref('');
const pending = ref(null);
const playing = ref('');
const lifetime = new AbortController();
let submission;
let playback;

function request(suffix = '', options = {}) {
  return configurationRequest({
    accountId: props.accountId,
    path: 'voice-tts/sessions' + suffix,
    signal: lifetime.signal,
    ...options,
  });
}

function stop() {
  playback?.controller.abort();
  playback?.context.close().catch(() => {});
  playback = undefined;
  playing.value = '';
}

function failure(e) {
  if (lifetime.signal.aborted) return;
  if ([401, 403].includes(e.status)) {
    stop();
    pending.value = null;
    rows.value = [];
    error.value = t('VOICE_SESSION.DENIED');
  } else if ([404, 409].includes(e.status))
    error.value = t('VOICE_SESSION.CONFLICT');
  else if (e.status === 400) error.value = t('VOICE_SESSION.INVALID');
  else error.value = t('VOICE_SESSION.UNAVAILABLE');
}

async function run(operation) {
  if (busy.value) return;
  busy.value = true;
  error.value = '';
  try {
    await operation();
  } catch (e) {
    failure(e);
  } finally {
    busy.value = false;
  }
}

function refresh() {
  pending.value = null;
  return run(async () => {
    const data = await request();
    rows.value = data.items;
  });
}

function save() {
  return run(async () => {
    const body = {
      schema_version: 1,
      locale: locale.value,
      utterance: text.value,
    };
    const signature = JSON.stringify(body);
    if (submission?.signature !== signature)
      submission = { signature, key: crypto.randomUUID() };
    const item = await request('', {
      method: 'POST',
      key: submission.key,
      body,
    });
    rows.value = [item, ...rows.value.filter(row => row.id !== item.id)];
    submission = null;
    text.value = '';
  });
}

async function play(row, prepared) {
  stop();
  if (lifetime.signal.aborted) return;
  const controller = new AbortController();
  try {
    error.value = '';
    const context = prepared || new AudioContext();
    playback = { controller, context };
    playing.value = row.id;
    await context.resume();
    const body = await request('/' + row.id + '/audio', {
      signal: controller.signal,
      audioStream: true,
    });
    await playVoice(body, context, controller.signal);
  } catch (e) {
    if (!controller.signal.aborted) failure(e);
  } finally {
    if (playback?.controller === controller) stop();
  }
}

function preview(row, input) {
  const file = input.files?.[0];
  if (!file) return;
  input.value = '';
  pending.value = null;
  run(async () => {
    if (file.size > 180000) {
      error.value = t('VOICE_SESSION.INVALID');
      return;
    }
    const bytes = new Uint8Array(await file.arrayBuffer());
    let binary = '';
    bytes.forEach(byte => {
      binary += String.fromCharCode(byte);
    });
    const data = await request('/' + row.id + '/commands', {
      method: 'POST',
      key: crypto.randomUUID(),
      body: {
        schema_version: 1,
        expected_version: row.version,
        mime: file.type.split(';')[0],
        audio: btoa(binary),
      },
    });
    pending.value = { row, intent: data.intent, proof: data.proof };
  });
}

function actionLabel(action) {
  if (action === 'play') return t('VOICE_SESSION.PLAY');
  if (action === 'stop') return t('VOICE_SESSION.STOP');
  return t('VOICE_SESSION.DELETE');
}

function confirm() {
  const { row, intent, proof } = pending.value;
  pending.value = null;
  run(async () => {
    const body = { schema_version: 1, expected_version: row.version };
    const suffix = '/' + row.id;
    let prepared;
    try {
      if (intent === 'play') {
        prepared = new AudioContext();
        await prepared.resume();
      }
      const result = proof
        ? await request(suffix + '/commands', {
            method: 'PATCH',
            body: { ...body, proof },
          })
        : await request(suffix, { method: 'DELETE', body });
      if (lifetime.signal.aborted) return;
      if (intent === 'delete') {
        if (playing.value === row.id) stop();
        rows.value = rows.value.filter(item => item.id !== row.id);
      } else {
        rows.value = rows.value.map(item =>
          item.id === row.id ? result.item : item
        );
        if (intent === 'stop') stop();
        else {
          play(result.item, prepared);
          prepared = undefined;
        }
      }
    } finally {
      if (prepared) await prepared.close();
    }
  });
}

onMounted(refresh);
onBeforeUnmount(() => {
  lifetime.abort();
  stop();
});
</script>

<template>
  <section class="grid gap-3 p-4 border rounded-lg border-n-weak">
    <h3>{{ t('VOICE_SESSION.TITLE') }}</h3>
    <form class="grid gap-2" @submit.prevent="save">
      <label>
        {{ t('VOICE_SESSION.LANGUAGE') }}
        <select v-model="locale" :disabled="busy">
          <option v-for="code in locales" :key="code">{{ code }}</option>
        </select>
      </label>
      <label>
        {{ t('VOICE_SESSION.TEXT') }}
        <textarea v-model="text" maxlength="1500" required :disabled="busy" />
      </label>
      <button type="submit" :disabled="busy || !text.trim()">
        {{ t('VOICE_SESSION.SAVE') }}
      </button>
    </form>
    <p v-if="error" role="alert">{{ error }}</p>
    <p v-if="busy" role="status">{{ t('VOICE_SESSION.WAIT') }}</p>
    <button type="button" :disabled="busy" @click="refresh">
      {{ t('VOICE_SESSION.RELOAD') }}
    </button>
    <button v-if="playing" type="button" @click="stop">
      {{ t('VOICE_SESSION.STOP') }}
    </button>
    <p v-if="!busy && !rows.length">{{ t('VOICE_SESSION.EMPTY') }}</p>
    <article v-for="row in rows" :key="row.id" class="grid gap-2">
      <p :lang="row.locale">{{ row.text }}</p>
      <button type="button" :disabled="busy" @click="play(row)">
        {{ t('VOICE_SESSION.PLAY') }}
      </button>
      <button
        type="button"
        :disabled="busy"
        @click="pending = { row, intent: 'delete' }"
      >
        {{ t('VOICE_SESSION.DELETE') }}
      </button>
      <label>
        {{ t('VOICE_SESSION.COMMAND') }}
        <input
          type="file"
          accept="audio/ogg,audio/webm"
          :disabled="busy"
          @change="preview(row, $event.target)"
        />
      </label>
      <div v-if="pending?.row.id === row.id" role="group">
        <p>
          {{
            t('VOICE_SESSION.CONFIRM', {
              action: actionLabel(pending.intent),
            })
          }}
        </p>
        <button type="button" :disabled="busy" @click="confirm">
          {{ t('VOICE_SESSION.APPLY') }}
        </button>
        <button type="button" @click="pending = null">
          {{ t('VOICE_SESSION.CANCEL') }}
        </button>
      </div>
    </article>
  </section>
</template>
