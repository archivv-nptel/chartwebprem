<script setup>
import { onMounted, ref, reactive } from 'vue';
import { useI18n } from 'vue-i18n';
import { useAbortableRequest } from 'dashboard/composables/useAbortableRequest';
import { configurationRequest } from '../configuration';

const props = defineProps({
  accountId: { type: [Number, String], required: true },
});
const { t } = useI18n();
const { run, isPending } = useAbortableRequest();
const path = 'multi-brand/brands';
const form = reactive({
  portal_id: '',
  domain: '',
  locale: 'en',
  brand_name: '',
  theme: { primary_color: '#0369a1' },
});
const items = ref([]);
const error = ref('');
const nextHook = {
  scheduled: 'init',
  initialized: 'mount',
  mounted: 'render',
  terminated: 'init',
};
let submission;

function nextLabel(item) {
  const hook = nextHook[item.payload.isolate_status];
  if (hook === 'mount') return t('PORTAL_BRAND.MOUNT');
  if (hook === 'render') return t('PORTAL_BRAND.RENDER');
  return t('PORTAL_BRAND.INIT');
}

function failure(status) {
  if ([401, 403].includes(status)) {
    items.value = [];
    return t('PORTAL_BRAND.DENIED');
  }
  if ([400, 404].includes(status)) return t('PORTAL_BRAND.INVALID');
  if (status === 409) return t('PORTAL_BRAND.STALE');
  return t('PORTAL_BRAND.ERROR');
}

async function execute(action, item) {
  if (isPending.value) return;
  error.value = '';
  try {
    await run(async signal => {
      const request = args =>
        configurationRequest({ accountId: props.accountId, signal, ...args });
      const body = { schema_version: 1 };
      if (action === 'create') {
        Object.assign(body, form, {
          capabilities: ['render_theme', 'custom_domain'],
        });
        const snapshot = JSON.stringify(body);
        if (submission?.snapshot !== snapshot)
          submission = { snapshot, key: crypto.randomUUID() };
        await request({ path, method: 'POST', key: submission.key, body });
        submission = null;
      }
      if (item) {
        body.expected_version = item.version;
        const remove = action === 'delete';
        if (!remove) body.hook = action;
        await request({
          path: path + '/' + item.id + (remove ? '' : '/hooks'),
          method: remove ? 'DELETE' : 'POST',
          body,
        });
      }
      if (signal.aborted) return;
      const data = await request({ path });
      if (!signal.aborted) items.value = data.portals;
    });
  } catch (e) {
    error.value = failure(e.status);
  }
}
onMounted(() => execute());
</script>

<template>
  <section class="p-4 border rounded-lg border-n-weak">
    <h3>{{ t('PORTAL_BRAND.TITLE') }}</h3>
    <form class="grid gap-2 sm:grid-cols-2" @submit.prevent="execute('create')">
      <label>
        <span>{{ t('PORTAL_BRAND.ID') }}</span>
        <input
          v-model.number="form.portal_id"
          class="w-full"
          type="number"
          min="1"
          required
        />
      </label>
      <label>
        <span>{{ t('PORTAL_BRAND.HOST') }}</span>
        <input
          v-model.trim="form.domain"
          class="w-full"
          maxlength="253"
          required
        />
      </label>
      <label>
        <span>{{ t('PORTAL_BRAND.LOCALE') }}</span>
        <input v-model.trim="form.locale" class="w-full" required />
      </label>
      <label>
        <span>{{ t('PORTAL_BRAND.NAME') }}</span>
        <input
          v-model.trim="form.brand_name"
          class="w-full"
          required
          maxlength="100"
        />
      </label>
      <label>
        <span>{{ t('PORTAL_BRAND.COLOR') }}</span>
        <input v-model="form.theme.primary_color" class="w-full" type="color" />
      </label>
      <button class="text-n-blue-11" :disabled="isPending">
        {{ t('PORTAL_BRAND.SAVE') }}
      </button>
    </form>
    <button :disabled="isPending" @click="execute()">
      {{ t('PORTAL_BRAND.RELOAD') }}
    </button>
    <p v-if="error" role="alert">{{ error }}</p>
    <p v-else-if="isPending" role="status">{{ t('PORTAL_BRAND.BUSY') }}</p>
    <p v-else-if="!items.length">{{ t('PORTAL_BRAND.EMPTY') }}</p>
    <div v-for="item in items" :key="item.id" class="flex flex-wrap gap-3 py-2">
      <span>{{ item.payload.brand_name }}</span>
      <span>{{ item.payload.domain }}</span>
      <span>{{ item.payload.binding.locale }}</span>
      <button
        v-if="nextHook[item.payload.isolate_status]"
        class="text-n-blue-11"
        :disabled="isPending"
        @click="execute(nextHook[item.payload.isolate_status], item)"
      >
        {{ nextLabel(item) }}
      </button>
      <button
        v-if="['init', 'mount', 'render'].includes(item.payload.current_hook)"
        :disabled="isPending"
        @click="execute('teardown', item)"
      >
        {{ t('PORTAL_BRAND.TEARDOWN') }}
      </button>
      <button :disabled="isPending" @click="execute('delete', item)">
        {{ t('PORTAL_BRAND.DELETE') }}
      </button>
    </div>
  </section>
</template>
