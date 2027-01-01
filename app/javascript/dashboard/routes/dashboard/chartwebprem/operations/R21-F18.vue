<script setup>
import { ref, onMounted } from 'vue';
import { useI18n } from 'vue-i18n';
import { useAbortableRequest } from 'dashboard/composables/useAbortableRequest';
import { configurationRequest } from '../configuration';

const props = defineProps({
  accountId: { type: [Number, String], required: true },
});
const { t } = useI18n();
const { run, isPending } = useAbortableRequest();
const path = 'e2ee-vault/secrets';
const rows = ref([]);
const selection = ref(null);
const picker = ref(null);
const error = ref('');
const removing = ref(null);
let requestKey;

function selectFile(event) {
  selection.value = event.target.files[0];
  requestKey = crypto.randomUUID();
}

function clearFile() {
  selection.value = null;
  if (picker.value) picker.value.value = '';
  requestKey = null;
}

async function packageData() {
  const file = selection.value;
  if (!file || file.size > 143360) throw new SyntaxError();
  const parsed = JSON.parse(await file.text());
  if (
    !parsed ||
    Object.keys(parsed).sort().join() !== 'attestation,ciphertext' ||
    typeof parsed.ciphertext !== 'string' ||
    !/^[A-Za-z0-9+/]{43,}={0,2}$/.test(parsed.ciphertext) ||
    typeof parsed.attestation !== 'string' ||
    !/^[\w-]+\.[\w-]+\.[\w-]+$/.test(parsed.attestation)
  )
    throw new SyntaxError();
  return {
    schema_version: 1,
    ciphertext: parsed.ciphertext,
    attestation: parsed.attestation,
  };
}

function download(data) {
  const url = URL.createObjectURL(
    new Blob([JSON.stringify(data.package)], { type: 'application/json' })
  );
  const link = document.createElement('a');
  link.href = url;
  link.download = 'r08-' + data.id + '.json';
  link.click();
  setTimeout(() => URL.revokeObjectURL(url), 1000);
}

function failed(e) {
  if (e instanceof SyntaxError || e.status === 400) {
    clearFile();
    return t('SEALED_VAULT.INVALID');
  }
  if (e.status === 409 || e.status === 404) return t('SEALED_VAULT.CONFLICT');
  rows.value = [];
  if ([401, 403].includes(e.status)) {
    clearFile();
    return t('SEALED_VAULT.DENIED');
  }
  return t('SEALED_VAULT.UNAVAILABLE');
}

async function mutate(request, action, item) {
  const target = item ? path + '/' + item.id : path;
  if (action === 'erase') {
    await request({
      path: target,
      method: 'DELETE',
      body: { schema_version: 1, expected_version: item.version },
    });
    return;
  }
  const body = await packageData();
  if (item) body.expected_version = item.version;
  await request({
    path: target,
    method: item ? 'PATCH' : 'POST',
    body,
    key: requestKey,
  });
  clearFile();
}

async function execute(action, item) {
  if (isPending.value) return;
  removing.value = null;
  error.value = '';
  try {
    await run(async signal => {
      const request = options =>
        configurationRequest({
          accountId: props.accountId,
          signal,
          ...options,
        });
      if (action === 'export') {
        const data = await request({ path: path + '/' + item.id });
        if (!signal.aborted) download(data);
        return;
      }
      if (action) await mutate(request, action, item);
      const data = await request({ path });
      if (!signal.aborted) rows.value = data.items;
    });
  } catch (e) {
    error.value = failed(e);
  }
}

onMounted(() => execute());
</script>

<template>
  <section class="grid gap-3 p-4 border rounded-lg border-n-weak">
    <h3>{{ t('SEALED_VAULT.TITLE') }}</h3>
    <p>{{ t('SEALED_VAULT.EXPLAIN') }}</p>
    <label>
      <span>{{ t('SEALED_VAULT.FILE') }}</span>
      <input
        ref="picker"
        type="file"
        accept=".json"
        :disabled="isPending"
        @change="selectFile"
      />
    </label>
    <button :disabled="isPending || !selection" @click="execute('save')">
      {{ t('SEALED_VAULT.SAVE') }}
    </button>
    <button :disabled="isPending" @click="execute()">
      {{ t('SEALED_VAULT.REFRESH') }}
    </button>
    <p v-if="error" role="alert">{{ error }}</p>
    <p v-else-if="isPending" role="status">{{ t('SEALED_VAULT.PENDING') }}</p>
    <p v-else-if="!rows.length">{{ t('SEALED_VAULT.EMPTY') }}</p>
    <article v-for="item in rows" :key="item.id" class="grid gap-2">
      <strong class="break-all">{{ item.payload.vault_id }}</strong>
      <p>
        {{
          t('SEALED_VAULT.EPOCH', {
            epoch: item.payload.epoch,
            version: item.version,
          })
        }}
      </p>
      <button :disabled="isPending" @click="execute('export', item)">
        {{ t('SEALED_VAULT.EXPORT') }}
      </button>
      <button
        :disabled="isPending || !selection"
        @click="execute('rotate', item)"
      >
        {{ t('SEALED_VAULT.ROTATE') }}
      </button>
      <template v-if="removing === item.id">
        <button :disabled="isPending" @click="execute('erase', item)">
          {{ t('SEALED_VAULT.CONFIRM') }}
        </button>
        <button @click="removing = null">{{ t('SEALED_VAULT.CANCEL') }}</button>
      </template>
      <button v-else :disabled="isPending" @click="removing = item.id">
        {{ t('SEALED_VAULT.ERASE') }}
      </button>
    </article>
  </section>
</template>
