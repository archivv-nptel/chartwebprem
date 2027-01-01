<script setup>
import { computed, onMounted, onUnmounted, ref, watch } from 'vue';
import { useI18n } from 'vue-i18n';
import { useAbortableRequest } from 'dashboard/composables/useAbortableRequest';
import { configurationRequest } from '../configuration';

const props = defineProps({
  accountId: { type: [String, Number], required: true },
});
const { t } = useI18n();
const { run, isPending } = useAbortableRequest();
const path = 'onboarding-importer/imports';
const rows = ref([]);
const templates = ref({});
const inboxes = ref([]);
const inbox = ref(null);
const template = ref('saas_support');
const mapping = ref(['email', 'name', 'external_id']);
const sample = ref(true);
const file = ref(null);
const uploadInput = ref(null);
const preview = ref(null);
const degraded = ref(false);
const error = ref('');
const columns = ['email', 'name', 'external_id'];
const canPreview = computed(() => inbox.value && (sample.value || file.value));
let timer;
let submission;
let revision = 0;

function reset() {
  revision += 1;
  preview.value = null;
  submission = null;
}

watch(sample, () => {
  file.value = null;
});
watch(template, value => {
  mapping.value = [...(templates.value[value]?.fields || columns)];
});
watch([inbox, template, sample, mapping, file], reset, { deep: true });

function failure(e) {
  if ([401, 403].includes(e.status)) {
    reset();
    rows.value = [];
    inboxes.value = [];
    file.value = null;
    return t('IMPORT_FLOW.DENIED');
  }
  if (e.status === 400 || e.status === 413) return t('IMPORT_FLOW.INVALID');
  if ([404, 409].includes(e.status)) return t('IMPORT_FLOW.CONFLICT');
  return t('IMPORT_FLOW.FAILED');
}

async function source() {
  const base = {
    schema_version: 1,
    template_key: template.value,
    inbox_id: inbox.value,
  };
  if (sample.value) return { ...base, sample: true };
  const upload = file.value;
  if (!upload || upload.size > 131072 || !/\.(json|csv)$/i.test(upload.name))
    throw Object.assign(new Error(), { status: 400 });
  return {
    ...base,
    format: upload.name.split('.').pop().toLowerCase(),
    mapping: Object.fromEntries(
      columns.map((field, i) => [field, mapping.value[i].trim()])
    ),
    content: await upload.text(),
  };
}

async function refresh(request, signal, reload) {
  const data = await request({ path });
  if (signal.aborted) return;
  rows.value = data.items;
  inboxes.value = data.inboxes;
  templates.value = data.templates;
  degraded.value = data.degraded;
  if (!templates.value[template.value]) template.value = 'saas_support';
  if (!data.inboxes.some(([id]) => id === inbox.value))
    inbox.value = data.inboxes[0]?.[0] || null;
  if (rows.value.some(item => item.payload.stage === 'running'))
    timer = setTimeout(reload, 2000);
}

async function command(request, action, item) {
  const target = path + '/' + item.id;
  const body = { schema_version: 1, expected_version: item.version };
  if (action === 'discard')
    return request({ path: target, method: 'DELETE', body });
  return request({
    path: target,
    method: 'PATCH',
    body: { ...body, command: action },
  });
}

async function execute(action, item) {
  if (isPending.value) return;
  clearTimeout(timer);
  timer = null;
  error.value = '';
  try {
    await run(async signal => {
      const request = args =>
        configurationRequest({ accountId: props.accountId, signal, ...args });
      if (action === 'preview') {
        reset();
        const current = revision;
        const body = await source();
        const report = await request({
          path: path + '/dry_run',
          method: 'POST',
          body,
        });
        if (current === revision && !signal.aborted) {
          preview.value = report;
          submission = { body, key: crypto.randomUUID() };
        }
        return;
      }
      if (action === 'save') {
        await request({ path, method: 'POST', ...submission });
        reset();
        file.value = null;
        if (uploadInput.value) uploadInput.value.value = '';
      }
      if (item) await command(request, action, item);
      if (!signal.aborted) await refresh(request, signal, () => execute());
    });
  } catch (e) {
    error.value = failure(e);
  } finally {
    if (!timer && rows.value.some(row => row.payload.stage === 'running'))
      timer = setTimeout(() => execute(), 2000);
  }
}
onMounted(() => execute());
onUnmounted(() => {
  rows.value = [];
  clearTimeout(timer);
});
</script>

<template>
  <section class="grid gap-3 p-4 border rounded-lg border-n-weak">
    <h3>{{ t('IMPORT_FLOW.TITLE') }}</h3>
    <p v-if="degraded" role="status">{{ t('IMPORT_FLOW.OFFLINE') }}</p>
    <p v-if="!isPending && !inboxes.length">{{ t('IMPORT_FLOW.NO_INBOX') }}</p>
    <fieldset v-else :disabled="isPending" class="grid gap-2">
      <label>
        <span>{{ t('IMPORT_FLOW.INBOX') }}</span>
        <select v-model="inbox">
          <option v-for="[id, label] in inboxes" :key="id" :value="id">
            {{ label }}
          </option>
        </select>
      </label>
      <label>
        <span>{{ t('IMPORT_FLOW.TEMPLATE') }}</span>
        <select v-model="template">
          <option v-for="(entry, id) in templates" :key="id" :value="id">
            {{ entry.label }}
          </option>
        </select>
      </label>
      <label>
        <input v-model="sample" type="checkbox" />
        <span>{{ t('IMPORT_FLOW.SAMPLE') }}</span>
      </label>
      <template v-if="!sample">
        <label>
          <span>{{ t('IMPORT_FLOW.FILE') }}</span>
          <input
            ref="uploadInput"
            type="file"
            accept=".json,.csv"
            @change="file = $event.target.files[0]"
          />
        </label>
        <label v-for="(field, index) in columns" :key="field">
          {{ t('IMPORT_FLOW.MAP', { field }) }}
          <input v-model="mapping[index]" maxlength="64" />
        </label>
      </template>
      <button :disabled="!canPreview" @click="execute('preview')">
        {{ t('IMPORT_FLOW.PREVIEW') }}
      </button>
      <div v-if="preview" class="grid gap-2">
        <p>
          {{
            t('IMPORT_FLOW.COUNTS', {
              valid: preview.valid_count,
              errors: preview.errors.length,
            })
          }}
        </p>
        <p v-for="issue in preview.errors" :key="issue.row">
          {{ t('IMPORT_FLOW.ROW', issue) }}
        </p>
        <button
          :disabled="degraded || !!preview.errors.length"
          @click="execute('save')"
        >
          {{ t('IMPORT_FLOW.SAVE') }}
        </button>
      </div>
    </fieldset>
    <button :disabled="isPending" @click="execute()">
      {{ t('IMPORT_FLOW.RELOAD') }}
    </button>
    <p v-if="error" role="alert">{{ error }}</p>
    <p v-else-if="isPending" role="status">{{ t('IMPORT_FLOW.BUSY') }}</p>
    <p v-else-if="!rows.length">{{ t('IMPORT_FLOW.EMPTY') }}</p>
    <article v-for="item in rows" :key="item.id" class="grid gap-2 py-2">
      <strong>{{
        t('IMPORT_FLOW.STATUS', {
          name: item.payload.template_key,
          stage: item.payload.stage,
        })
      }}</strong>
      <p>
        {{
          t('IMPORT_FLOW.PROGRESS', {
            count: item.payload.cursor,
            total: item.payload.valid_count,
          })
        }}
      </p>
      <p v-if="item.payload.stage === 'interrupted'">
        {{ t('IMPORT_FLOW.INTERRUPTED') }}
      </p>
      <button
        v-if="item.payload.stage === 'running'"
        :disabled="isPending"
        @click="execute('pause', item)"
      >
        {{ t('IMPORT_FLOW.PAUSE') }}
      </button>
      <template v-else>
        <button
          v-if="item.payload.stage !== 'imported'"
          :disabled="isPending || degraded"
          @click="execute('start', item)"
        >
          {{ t('IMPORT_FLOW.START') }}
        </button>
        <button :disabled="isPending" @click="execute('discard', item)">
          {{
            item.payload.sample
              ? t('IMPORT_FLOW.UNDO')
              : t('IMPORT_FLOW.DISCARD')
          }}
        </button>
      </template>
    </article>
  </section>
</template>
