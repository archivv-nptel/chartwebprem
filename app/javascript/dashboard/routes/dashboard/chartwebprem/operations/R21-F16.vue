<script setup>
import { onMounted, onUnmounted, ref } from 'vue';
import { useI18n } from 'vue-i18n';
import { useAbortableRequest } from 'dashboard/composables/useAbortableRequest';
import { configurationRequest } from '../configuration';

const props = defineProps({
  accountId: { type: [Number, String], required: true },
});
const { t } = useI18n();
const { run, isPending } = useAbortableRequest();
const path = 'sdk-grants/grants';
const name = ref('');
const options = ref([]);
const scopes = ref([]);
const lifetime = ref(24);
const secret = ref('');
const rows = ref([]);
const error = ref('');
let submission;
let conceal;

function hide() {
  clearTimeout(conceal);
  secret.value = '';
}
onUnmounted(hide);

function failure(e) {
  if ([401, 403].includes(e.status)) {
    rows.value = [];
    options.value = [];
    hide();
    return t('SDK_GRANTS.DENIED');
  }
  if (e.status === 400) return t('SDK_GRANTS.INVALID');
  if ([404, 409].includes(e.status)) return t('SDK_GRANTS.CONFLICT');
  return t('SDK_GRANTS.FAILED');
}

async function issue(request, signal, item) {
  const endpoint = item ? path + '/' + item.id + '/rotate' : path;
  const body = item
    ? {
        schema_version: 1,
        expected_version: item.version,
        ttl_seconds: lifetime.value * 3600,
      }
    : {
        schema_version: 1,
        name: name.value.trim(),
        scopes: scopes.value,
        ttl_seconds: lifetime.value * 3600,
      };
  const snapshot = JSON.stringify([endpoint, body]);
  if (submission?.snapshot !== snapshot)
    submission = { snapshot, key: crypto.randomUUID() };
  const result = await request({
    path: endpoint,
    method: 'POST',
    key: submission.key,
    body,
  });
  if (signal.aborted) return;
  submission = null;
  name.value = '';
  scopes.value = [];
  secret.value = result.issued_token_once || '';
  if (!secret.value) error.value = t('SDK_GRANTS.REPLAY');
  else conceal = setTimeout(hide, 60000);
}

async function execute(action, item) {
  if (isPending.value) return;
  hide();
  error.value = '';
  try {
    await run(async signal => {
      const request = args =>
        configurationRequest({ accountId: props.accountId, signal, ...args });
      if (action === 'create' || action === 'rotate')
        await issue(request, signal, item);
      if (action === 'revoke') {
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
      options.value = data.scopes;
    });
  } catch (e) {
    error.value = failure(e);
  }
}
onMounted(() => execute());
</script>

<template>
  <section class="p-4 border rounded-lg border-n-weak">
    <h3>{{ t('SDK_GRANTS.TITLE') }}</h3>
    <form class="grid gap-2" @submit.prevent="execute('create')">
      <label>
        {{ t('SDK_GRANTS.NAME') }}
        <input v-model="name" required maxlength="128" autocomplete="off" />
      </label>
      <label>
        {{ t('SDK_GRANTS.HOURS') }}
        <input
          v-model.number="lifetime"
          type="number"
          required
          min="1"
          max="2160"
        />
      </label>
      <fieldset>
        <legend>{{ t('SDK_GRANTS.SCOPES') }}</legend>
        <label v-for="scope in options" :key="scope" class="flex gap-2">
          <input v-model="scopes" type="checkbox" :value="scope" />
          {{ scope }}
        </label>
      </fieldset>
      <button
        class="text-n-blue-11"
        :disabled="isPending || !name.trim() || !scopes.length"
      >
        {{ t('SDK_GRANTS.ISSUE') }}
      </button>
    </form>
    <div v-if="secret" class="grid gap-2">
      <p role="status">{{ t('SDK_GRANTS.ONCE') }}</p>
      <label>
        {{ t('SDK_GRANTS.TOKEN') }}
        <input
          :value="secret"
          readonly
          autocomplete="off"
          @focus="$event.target.select()"
        />
      </label>
      <button @click="hide">{{ t('SDK_GRANTS.HIDE') }}</button>
    </div>
    <button :disabled="isPending" @click="execute()">
      {{ t('SDK_GRANTS.RELOAD') }}
    </button>
    <p v-if="error" role="alert">{{ error }}</p>
    <p v-else-if="isPending" role="status">{{ t('SDK_GRANTS.BUSY') }}</p>
    <p v-else-if="!rows.length">{{ t('SDK_GRANTS.EMPTY') }}</p>
    <article v-for="item in rows" :key="item.id" class="grid gap-2 py-2">
      <strong>{{ item.payload.name }}</strong>
      <p>{{ item.payload.scopes.join(', ') }}</p>
      <p>
        {{
          t('SDK_GRANTS.EXPIRES', {
            date: new Date(item.payload.expires_at * 1000).toLocaleString(),
          })
        }}
      </p>
      <button
        :disabled="
          isPending ||
          !Number.isInteger(lifetime) ||
          lifetime < 1 ||
          lifetime > 2160
        "
        @click="execute('rotate', item)"
      >
        {{ t('SDK_GRANTS.ROTATE', { hours: lifetime }) }}
      </button>
      <button
        :disabled="isPending"
        class="text-n-ruby-11"
        @click="execute('revoke', item)"
      >
        {{ t('SDK_GRANTS.REVOKE') }}
      </button>
    </article>
  </section>
</template>
