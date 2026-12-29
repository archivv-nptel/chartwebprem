<script setup>
import { computed, ref, onMounted } from 'vue';
import { useI18n } from 'vue-i18n';
import { useAbortableRequest } from 'dashboard/composables/useAbortableRequest';
import { configurationRequest } from '../configuration';

const props = defineProps({
  accountId: { type: [Number, String], required: true },
});
const { t } = useI18n();
const { run, isPending } = useAbortableRequest();
const path = 'mcp-gateway/invocations';
const state = ref(null);
const error = ref('');
const capability = ref('');
const selected = ref('');
const input = ref('{}');
const key = ref(crypto.randomUUID());
const result = ref(null);
const tool = computed(() =>
  state.value?.tools.find(item => item.name === selected.value)
);

function resetKey() {
  result.value = null;
  key.value = crypto.randomUUID();
}
function failure(e) {
  if ([401, 403].includes(e.status)) {
    state.value = null;
    return t('MCP_TOOLS.DENIED');
  }
  if ([400, 404].includes(e.status) || e instanceof SyntaxError)
    return t('MCP_TOOLS.INVALID');
  if (e.status === 409) return t('MCP_TOOLS.CONFLICT');
  return t('MCP_TOOLS.FAILED');
}
function invocation() {
  return {
    schema_version: 1,
    jsonrpc: '2.0',
    id: key.value,
    method: 'tools/call',
    params: {
      name: tool.value.name,
      version: tool.value.version,
      arguments: JSON.parse(input.value),
    },
  };
}
async function execute(action, item) {
  if (isPending.value) return;
  error.value = '';
  result.value = null;
  const token = capability.value;
  capability.value = '';
  try {
    await run(async signal => {
      const request = args =>
        configurationRequest({ accountId: props.accountId, signal, ...args });
      let response;
      if (action === 'call') {
        response = await request({
          path,
          method: 'POST',
          body: invocation(),
          key: key.value,
          capability: token,
        });
      } else if (action === 'inspect') {
        response = await request({
          path: path + '/' + item.id,
          capability: token,
        });
      } else if (item) {
        response = await request({
          path: path + '/' + item.id + '/decision',
          method: 'POST',
          body: {
            schema_version: 1,
            expected_version: item.version,
            decision: action,
          },
          capability: token,
        });
      }
      if (signal.aborted) return;
      const data = await request({ path });
      if (signal.aborted) return;
      state.value = data;
      result.value = response;
    });
  } catch (e) {
    error.value = failure(e);
  }
}
onMounted(() => execute());
</script>

<template>
  <section class="p-4 border rounded-lg border-n-weak">
    <h3>{{ t('MCP_TOOLS.TITLE') }}</h3>
    <p>{{ t('MCP_TOOLS.HELP') }}</p>
    <button :disabled="isPending" @click="execute()">
      {{ t('MCP_TOOLS.RELOAD') }}
    </button>
    <p v-if="error" role="alert">{{ error }}</p>
    <p v-else-if="isPending" role="status">{{ t('MCP_TOOLS.BUSY') }}</p>
    <p v-else-if="!state?.tools.length">{{ t('MCP_TOOLS.EMPTY') }}</p>
    <label>
      <span>{{ t('MCP_TOOLS.TOKEN') }}</span>
      <input
        v-model.trim="capability"
        type="password"
        autocomplete="off"
        :disabled="isPending"
      />
    </label>
    <form
      v-if="state?.tools.length"
      class="grid gap-2"
      @submit.prevent="execute('call')"
    >
      <label>
        <span>{{ t('MCP_TOOLS.TOOL') }}</span>
        <select v-model="selected" required>
          <option
            v-for="item in state.tools"
            :key="item.name"
            :value="item.name"
          >
            {{ item.name }}
          </option>
        </select>
      </label>
      <pre v-if="tool" class="overflow-auto">{{
        JSON.stringify(tool, null, 2)
      }}</pre>
      <label>
        <span>{{ t('MCP_TOOLS.ARGS') }}</span>
        <textarea v-model="input" required maxlength="16384" />
      </label>
      <label>
        <span>{{ t('MCP_TOOLS.KEY') }}</span>
        <input v-model.trim="key" maxlength="128" required />
      </label>
      <button type="button" :disabled="isPending" @click="resetKey">
        {{ t('MCP_TOOLS.NEW') }}
      </button>
      <button
        class="text-n-blue-11"
        :disabled="!tool || !capability || isPending"
      >
        {{ t('MCP_TOOLS.SUBMIT') }}
      </button>
    </form>
    <pre v-if="result" class="overflow-auto" role="status">{{
      JSON.stringify(result, null, 2)
    }}</pre>
    <div
      v-for="item in state?.invocations"
      :key="item.id"
      class="flex flex-wrap gap-3 py-2"
    >
      <span>{{ item.name }}</span>
      <code>{{ item.id }}</code>
      <span>{{ item.phase }}</span>
      <button
        :disabled="!capability || isPending"
        @click="execute('inspect', item)"
      >
        {{ t('MCP_TOOLS.INSPECT') }}
      </button>
      <template v-if="item.phase === 'pending_approval'">
        <button
          :disabled="!capability || isPending"
          @click="execute('approved', item)"
        >
          {{ t('MCP_TOOLS.APPROVE') }}
        </button>
        <button
          :disabled="!capability || isPending"
          @click="execute('rejected', item)"
        >
          {{ t('MCP_TOOLS.REJECT') }}
        </button>
      </template>
    </div>
  </section>
</template>
