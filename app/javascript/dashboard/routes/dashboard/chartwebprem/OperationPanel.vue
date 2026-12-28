<script setup>
import { computed, onMounted, ref } from 'vue';
import { useI18n } from 'vue-i18n';
import { RouterLink } from 'vue-router';
import { useAbortableRequest } from 'dashboard/composables/useAbortableRequest';
import { configurationRequest } from './configuration';

const props = defineProps({
  accountId: { type: [String, Number], required: true },
  feature: { type: Object, required: true },
  definition: { type: Object, required: true },
});
const { t } = useI18n();
const { run, isPending } = useAbortableRequest();
const { collection, fields, label, action } = props.definition;
const base = [props.feature.path, collection].join('/');
const rows = ref([]);
const incoming = ref([]);
const current = ref(null);
const removing = ref('');
const draft = ref({});
const question = ref('');
const result = ref('');
const error = ref('');
const selectedPolicy = ref('');
const started = ref('');
const labels = computed(() => ({
  messages: t('CW_OP.messages'),
  articles: t('CW_OP.articles'),
  policies: t('CW_OP.policies'),
  channel: t('CW_OP.channel'),
  title: t('CW_OP.title'),
  name: t('CW_OP.name'),
  priority: t('CW_OP.priority'),
  first_response_minutes: t('CW_OP.first_response_minutes'),
  resolution_minutes: t('CW_OP.resolution_minutes'),
  body: t('CW_OP.body'),
  deflect: t('CW_OP.deflect'),
  evaluate: t('CW_OP.evaluate'),
}));
let last;

const formFields = computed(() =>
  fields.filter(f => !current.value || !f.immutable)
);
function reset(row = null) {
  current.value = row;
  removing.value = '';
  draft.value = Object.fromEntries(
    fields.map(f => [f.name, row?.payload[f.name] ?? f.initial ?? ''])
  );
}

async function send(signal, suffix = '', method = 'GET', body = undefined) {
  const path = base + suffix;
  const params = { accountId: props.accountId, path, method, signal, body };
  if (method === 'POST') {
    const fingerprint = JSON.stringify([path, body]);
    if (last?.fingerprint !== fingerprint) {
      last = { fingerprint, key: crypto.randomUUID() };
    }
    params.key = last.key;
  }
  return configurationRequest(params);
}

async function perform(operation) {
  error.value = '';
  result.value = '';
  try {
    await run(async signal => {
      if (operation) {
        const output = await operation(signal);
        if (signal.aborted) return;
        last = null;
        if (output?.summary) {
          result.value = output.summary;
          return;
        }
        reset();
        result.value = t('CW_CONFIG.SAVED');
      }
      const data = await send(signal);
      if (!signal.aborted) {
        rows.value = data[collection];
        incoming.value = data.incoming || [];
      }
    });
  } catch (e) {
    if ([401, 403].includes(e.status)) {
      rows.value = [];
      incoming.value = [];
      last = null;
      question.value = '';
      reset();
      error.value = t('CW_CONFIG.DENIED');
    } else if (e.status === 409) {
      error.value = t('CW_CONFIG.CONFLICT');
    } else {
      error.value = e.status === 400 ? t('CW_OP.INVALID') : t('CW_OP.ERROR');
    }
  }
}

function save() {
  const editing = current.value;
  return perform(async signal => {
    const data = Object.fromEntries(
      formFields.value.map(f => [f.name, draft.value[f.name]])
    );
    const body = { schema_version: 1, ...data };
    if (props.definition.prepare) await props.definition.prepare(body);
    if (!editing) return send(signal, '', 'POST', body);
    body.expected_version = editing.version;
    return send(signal, '/' + editing.id, 'PATCH', body);
  });
}

function remove(row) {
  perform(signal =>
    send(signal, '/' + row.id, 'DELETE', {
      schema_version: 1,
      expected_version: row.version,
    })
  );
}

function handoff(message) {
  perform(async signal => {
    await send(signal, '/handoff', 'POST', {
      schema_version: 1,
      checksum: message.checksum,
      message_id: message.id,
    });
    return { summary: t('CW_OP.NOTED') };
  });
}

function assess() {
  perform(async signal => {
    const body = action.request(
      question.value,
      selectedPolicy.value,
      started.value
    );
    const data = await send(signal, '/' + action.path, 'POST', body);
    return { summary: action.summary(data, t) };
  });
}

onMounted(() => {
  reset();
  perform();
});
</script>

<template>
  <section class="mb-6 rounded-xl border border-n-weak p-4">
    <h3 class="mb-3 font-semibold">{{ labels[collection] }}</h3>
    <p v-if="error" role="alert" class="text-n-ruby-11">{{ error }}</p>
    <p v-if="result" role="status">{{ result }}</p>
    <p v-if="isPending" role="status">{{ t('CW_OP.BUSY') }}</p>
    <fieldset :disabled="isPending">
      <button
        type="button"
        class="text-n-brand"
        @click="
          reset();
          perform();
        "
      >
        {{ t('CW_CONFIG.RELOAD') }}
      </button>
      <ul v-if="incoming.length" class="mb-4 divide-y divide-n-weak">
        <li
          v-for="message in incoming"
          :key="message.id"
          class="flex gap-3 py-2"
        >
          <RouterLink
            :to="
              '/app/accounts/' +
              accountId +
              '/conversations/' +
              message.conversation_id
            "
          >
            {{ message.channel }} {{ message.conversation_id }}
          </RouterLink>
          <span class="min-w-0 flex-1 truncate">{{ message.excerpt }}</span>
          <button type="button" @click="handoff(message)">
            {{ t('CW_OP.HANDOFF') }}
          </button>
        </li>
      </ul>
      <ul class="mb-4 divide-y divide-n-weak">
        <li v-for="row in rows" :key="row.id" class="flex gap-3 py-2">
          <span class="min-w-0 flex-1 truncate">{{ label(row.payload) }}</span>
          <button type="button" @click="reset(row)">
            {{ t('CW_CONFIG.EDIT') }}
          </button>
          <button
            v-if="removing !== row.id"
            type="button"
            @click="removing = row.id"
          >
            {{ t('CW_CONFIG.DELETE') }}
          </button>
          <template v-else>
            <button type="button" @click="remove(row)">
              {{ t('CW_CONFIG.CONFIRM') }}
            </button>
            <button type="button" @click="removing = ''">
              {{ t('CW_CONFIG.CANCEL') }}
            </button>
          </template>
        </li>
      </ul>
      <p v-if="!isPending && !error && !rows.length">{{ t('CW_OP.EMPTY') }}</p>
      <form class="mt-3" @submit.prevent="save">
        <label v-for="field in formFields" :key="field.name" class="block">
          {{ labels[field.name] }}
          <select v-if="field.values" v-model="draft[field.name]" required>
            <option v-for="value in field.values" :key="value" :value="value">
              {{ value }}
            </option>
          </select>
          <textarea
            v-else-if="field.large"
            v-model="draft[field.name]"
            required
            rows="3"
          />
          <input
            v-else-if="field.numeric"
            v-model.number="draft[field.name]"
            required
            type="number"
            min="1"
            max="525600"
          />
          <input v-else v-model="draft[field.name]" required type="text" />
        </label>
        <button type="submit" class="mr-4 text-n-brand">
          {{ current ? t('CW_CONFIG.SAVE') : t('CW_OP.ADD') }}
        </button>
        <button v-if="current" type="button" @click="reset()">
          {{ t('CW_CONFIG.CANCEL') }}
        </button>
      </form>
      <form v-if="action && rows.length" class="mt-5" @submit.prevent="assess">
        <template v-if="action.policy">
          <label>
            {{ t('CW_OP.POLICY') }}
            <select v-model="selectedPolicy" required>
              <option v-for="row in rows" :key="row.id" :value="row.id">
                {{ label(row.payload) }}
              </option>
            </select>
          </label>
          <label>
            {{ t('CW_OP.START') }}
            <input v-model="started" type="datetime-local" required />
          </label>
        </template>
        <label>
          {{ t('CW_OP.QUESTION') }}
          <textarea v-model="question" required />
        </label>
        <button type="submit" class="text-n-brand">
          {{ labels[action.path] }}
        </button>
      </form>
    </fieldset>
  </section>
</template>
