<script setup>
import { computed, onMounted, ref } from 'vue';
import { useI18n } from 'vue-i18n';
import { useAbortableRequest } from 'dashboard/composables/useAbortableRequest';
import { configurationRequest } from '../configuration';

const props = defineProps({
  accountId: { type: [Number, String], required: true },
});
const { t } = useI18n();
const { run, isPending } = useAbortableRequest();
const path = 'ai-router-dlp/policies';
const catalog = ref(null);
const policy = ref(null);
const form = ref({});
const confirm = ref(false);
const prompt = ref('');
const result = ref(null);
const error = ref('');
const saved = ref('');
const ready = computed(
  () => policy.value && saved.value === JSON.stringify(form.value)
);
let submission;

function select(row = null) {
  policy.value = row;
  prompt.value = '';
  result.value = null;
  error.value = '';
  confirm.value = false;
  submission = null;
  const source = row?.payload;
  form.value = {
    name: source?.name || '',
    models: source?.candidates.map(model => model.id) || [],
    dlp_mode: source?.dlp_mode || 'block',
    max_cost_per_1k: source?.max_cost_per_1k ?? catalog.value?.max_cost_per_1k,
    min_quality: source?.min_quality ?? 0,
    max_latency_ms: source?.max_latency_ms ?? 1000,
  };
  saved.value = JSON.stringify(form.value);
}

function failure(status) {
  if ([401, 403].includes(status)) {
    select();
    catalog.value = null;
    return t('R38_ROUTING.DENIED');
  }
  if ([404, 409].includes(status)) return t('R38_ROUTING.STALE');
  if (status === 400 || status === 502) return t('R38_ROUTING.INVALID');
  return t('R38_ROUTING.FAILED');
}

function keyed(options) {
  const snapshot = JSON.stringify(options);
  if (submission?.snapshot !== snapshot)
    submission = { snapshot, key: crypto.randomUUID() };
  return { ...options, key: submission.key };
}

async function execute(options, completion = false) {
  if (isPending.value) return;
  error.value = '';
  result.value = null;
  try {
    await run(async signal => {
      const request = args =>
        configurationRequest({ accountId: props.accountId, signal, ...args });
      const reply = options ? await request(options) : null;
      if (signal.aborted) return;
      if (completion) {
        result.value = reply;
        prompt.value = '';
        submission = null;
        return;
      }
      const data = await request({ path });
      if (signal.aborted) return;
      catalog.value = data;
      select(data.policies.find(row => row.id === reply?.id) || null);
    });
  } catch (e) {
    error.value = failure(e.status);
  }
}
function save() {
  const body = { schema_version: 1, ...form.value };
  if (!policy.value) return execute(keyed({ path, method: 'POST', body }));
  body.expected_version = policy.value.version;
  return execute({ path: path + '/' + policy.value.id, method: 'PATCH', body });
}
function remove() {
  if (!confirm.value) {
    confirm.value = true;
    return;
  }
  execute({
    path: path + '/' + policy.value.id,
    method: 'DELETE',
    body: { schema_version: 1, expected_version: policy.value.version },
  });
}
function complete() {
  const body = {
    schema_version: 1,
    expected_version: policy.value.version,
    prompt: prompt.value,
  };
  execute(
    keyed({
      path: path + '/' + policy.value.id + '/completions',
      method: 'POST',
      body,
    }),
    true
  );
}
onMounted(() => execute());
</script>

<template>
  <section
    class="mb-6 rounded-xl border border-n-weak bg-n-solid-1 p-4"
    :aria-busy="isPending"
  >
    <h3 class="font-semibold">{{ t('R38_ROUTING.TITLE') }}</h3>
    <p class="mt-1 text-sm text-n-slate-11">
      {{ t('R38_ROUTING.DESCRIPTION') }}
    </p>
    <p v-if="isPending" role="status">{{ t('R38_ROUTING.LOADING') }}</p>
    <p v-if="error" role="alert" class="text-n-ruby-11">{{ error }}</p>
    <button
      type="button"
      class="my-2 underline"
      :disabled="isPending"
      @click="execute()"
    >
      {{ t('R38_ROUTING.RELOAD') }}
    </button>
    <fieldset v-if="catalog" :disabled="isPending" class="grid gap-3">
      <p v-if="!catalog.policies.length">{{ t('R38_ROUTING.EMPTY') }}</p>
      <div v-else class="flex flex-wrap gap-3">
        <button type="button" class="underline" @click="select()">
          {{ t('R38_ROUTING.NEW') }}
        </button>
        <button
          v-for="row in catalog.policies"
          :key="row.id"
          type="button"
          class="rounded-lg border border-n-weak px-3 py-2"
          :aria-pressed="policy?.id === row.id"
          @click="select(row)"
        >
          {{
            t('R38_ROUTING.VERSION', {
              name: row.payload.name,
              version: row.version,
            })
          }}
        </button>
      </div>
      <form class="grid gap-2" @submit.prevent="save">
        <label>
          <span>{{ t('R38_ROUTING.NAME') }}</span>
          <input
            v-model="form.name"
            required
            maxlength="64"
            autocomplete="off"
          />
        </label>
        <div class="grid gap-2 md:grid-cols-3">
          <label>
            <span>{{ t('R38_ROUTING.COST') }}</span>
            <input
              v-model.number="form.max_cost_per_1k"
              type="number"
              min="0"
              :max="catalog.max_cost_per_1k"
              step="any"
              required
            />
          </label>
          <label>
            <span>{{ t('R38_ROUTING.LATENCY') }}</span>
            <input
              v-model.number="form.max_latency_ms"
              type="number"
              min="0"
              max="30000"
              step="any"
              required
            />
          </label>
          <label>
            <span>{{ t('R38_ROUTING.QUALITY') }}</span>
            <input
              v-model.number="form.min_quality"
              type="number"
              min="0"
              max="1"
              step="any"
              required
            />
          </label>
        </div>
        <label>
          <span>{{ t('R38_ROUTING.MODE') }}</span>
          <select v-model="form.dlp_mode">
            <option value="block">{{ t('R38_ROUTING.BLOCK') }}</option>
            <option value="redact">{{ t('R38_ROUTING.REDACT') }}</option>
          </select>
        </label>
        <fieldset>
          <legend class="font-semibold">{{ t('R38_ROUTING.MODELS') }}</legend>
          <label
            v-for="model in catalog.models"
            :key="model.id"
            class="flex items-center gap-2"
          >
            <input v-model="form.models" type="checkbox" :value="model.id" />
            {{
              t('R38_ROUTING.MODEL', {
                name: model.id,
                price: model.cost_per_1k,
                latency: model.latency_ms,
                quality: model.quality_score,
              })
            }}
          </label>
        </fieldset>
        <div class="flex gap-3">
          <button
            type="submit"
            :disabled="!form.models.length"
            class="rounded-lg bg-n-brand px-4 py-2 text-white disabled:opacity-50"
          >
            {{ policy ? t('R38_ROUTING.CHANGE') : t('R38_ROUTING.SAVE') }}
          </button>
          <button
            v-if="policy"
            type="button"
            class="underline text-n-ruby-11"
            @click="remove"
          >
            {{ confirm ? t('R38_ROUTING.CONFIRM') : t('R38_ROUTING.REMOVE') }}
          </button>
        </div>
      </form>
      <form v-if="ready" @submit.prevent="complete">
        <label>
          <span>{{ t('R38_ROUTING.INPUT') }}</span>
          <textarea
            v-model="prompt"
            autocomplete="off"
            maxlength="16384"
            required
          />
        </label>
        <button type="submit" class="underline" :disabled="!prompt.trim()">
          {{ t('R38_ROUTING.RUN') }}
        </button>
        <div v-if="result" role="status">
          <p>{{ t('R38_ROUTING.RESULT', { model: result.model }) }}</p>
          <p class="whitespace-pre-wrap break-words">
            {{ result.content || t('R38_ROUTING.RECEIPT') }}
          </p>
        </div>
      </form>
    </fieldset>
  </section>
</template>
