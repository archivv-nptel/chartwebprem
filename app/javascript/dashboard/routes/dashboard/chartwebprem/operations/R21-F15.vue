<script setup>
import { onMounted, ref } from 'vue';
import { useI18n } from 'vue-i18n';
import { useAbortableRequest } from 'dashboard/composables/useAbortableRequest';
import { configurationRequest } from '../configuration';

const props = defineProps({
  accountId: { type: [Number, String], required: true },
});
const { t } = useI18n();
const { run, isPending } = useAbortableRequest();
const path = 'ci-quality-suite/snapshots';
const input = ref('');
const baseline = ref('');
const rows = ref([]);
const error = ref('');
let submission;

function failure(e) {
  if ([401, 403].includes(e.status)) {
    rows.value = [];
    input.value = '';
    baseline.value = '';
    return t('QUALITY_SUITE.DENIED');
  }
  if (e.status === 400 || e instanceof SyntaxError)
    return t('QUALITY_SUITE.INVALID');
  if ([404, 409].includes(e.status)) return t('QUALITY_SUITE.CONFLICT');
  return t('QUALITY_SUITE.FAILED');
}

async function execute(action, item) {
  if (isPending.value) return;
  error.value = '';
  try {
    await run(async signal => {
      const request = args =>
        configurationRequest({ accountId: props.accountId, signal, ...args });
      if (action === 'create') {
        const body = {
          schema_version: 1,
          candidate_schema: JSON.parse(input.value),
        };
        const snapshot = JSON.stringify(body);
        if (submission?.snapshot !== snapshot)
          submission = { snapshot, key: crypto.randomUUID() };
        await request({ path, method: 'POST', key: submission.key, body });
        submission = null;
      } else if (item) {
        await request({
          path: path + '/' + item.id,
          method: 'DELETE',
          body: { schema_version: 1, expected_version: item.version },
        });
      }
      if (signal.aborted) return;
      const data = await request({ path });
      if (signal.aborted) return;
      rows.value = data.items;
      baseline.value = JSON.stringify(data.schema, null, 2);
      if (!input.value) input.value = baseline.value;
    });
  } catch (e) {
    error.value = failure(e);
  }
}
onMounted(() => execute());
</script>

<template>
  <section class="p-4 border rounded-lg border-n-weak">
    <h3>{{ t('QUALITY_SUITE.TITLE') }}</h3>
    <p>{{ t('QUALITY_SUITE.HELP') }}</p>
    <form class="grid gap-2" @submit.prevent="execute('create')">
      <label>
        <span>{{ t('QUALITY_SUITE.SCHEMA') }}</span>
        <textarea
          v-model="input"
          class="w-full font-mono"
          rows="8"
          required
          maxlength="16384"
        />
      </label>
      <button
        type="button"
        :disabled="isPending || !baseline"
        @click="input = baseline"
      >
        {{ t('QUALITY_SUITE.RESET') }}
      </button>
      <button class="text-n-blue-11" :disabled="isPending || !baseline">
        {{ t('QUALITY_SUITE.CHECK') }}
      </button>
    </form>
    <button :disabled="isPending" @click="execute()">
      {{ t('QUALITY_SUITE.RELOAD') }}
    </button>
    <p v-if="error" role="alert">{{ error }}</p>
    <p v-else-if="isPending" role="status">{{ t('QUALITY_SUITE.BUSY') }}</p>
    <p v-else-if="!rows.length">{{ t('QUALITY_SUITE.EMPTY') }}</p>
    <div v-for="item in rows" :key="item.id" class="grid gap-2 py-2">
      <code class="break-all">{{ item.payload.schema_sha256 }}</code>
      <p v-if="item.payload.degraded">{{ t('QUALITY_SUITE.DEGRADED') }}</p>
      <p v-else-if="item.payload.compatible">{{ t('QUALITY_SUITE.PASS') }}</p>
      <p v-else>{{ t('QUALITY_SUITE.BLOCK') }}</p>
      <ul>
        <li
          v-for="change in item.payload.changes"
          :key="change.path + change.kind"
        >
          <code>{{ change.path }}</code>
          <span>{{ change.kind }}</span>
        </li>
      </ul>
      <button :disabled="isPending" @click="execute('delete', item)">
        {{ t('QUALITY_SUITE.REMOVE') }}
      </button>
    </div>
  </section>
</template>
