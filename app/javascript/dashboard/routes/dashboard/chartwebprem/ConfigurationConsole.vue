<script setup>
import { computed, defineAsyncComponent, ref, watch } from 'vue';
import { useI18n } from 'vue-i18n';
import { useAccount } from 'dashboard/composables/useAccount';
import { useAbortableRequest } from 'dashboard/composables/useAbortableRequest';
import Button from 'dashboard/components-next/button/Button.vue';
import SlaAlerts from './SlaAlerts.vue';
import TicketOperation from './TicketOperation.vue';
import { configurationRequest } from './configuration';

const props = defineProps({ batch: { type: Number, required: true } });
const { accountId } = useAccount();
const { t } = useI18n();
const { run, abort, isPending } = useAbortableRequest();
const catalog = ref([]);
const writing = ref(false);
const selected = ref(0);
const items = ref([]);
const usage = ref(0);
const error = ref('');
const notice = ref('');
const entity = ref('');
const payload = ref('');
const state = ref('active');
const editing = ref(null);
const deleting = ref(null);
const page = ref(1);
const feature = computed(() => catalog.value[selected.value]);
const modules = import.meta.glob('./operations/R21-F*.vue');
const operationPanels = Object.fromEntries(
  Object.entries(modules).map(([path, loader]) => [
    path.split('/').pop().replace('.vue', ''),
    defineAsyncComponent(loader),
  ])
);
const operationPanel = computed(() => operationPanels[feature.value?.id]);
let submission;

function resetForm() {
  editing.value = null;
  deleting.value = null;
  entity.value = '';
  payload.value = '';
  state.value = 'active';
  submission = null;
}

function edit(item) {
  resetForm();
  editing.value = item;
  entity.value = item.entity_key;
  state.value = item.status;
  payload.value = JSON.stringify(item.payload, null, 2);
}

function request(signal, path, options) {
  return configurationRequest({
    accountId: accountId.value,
    signal,
    path,
    page: page.value,
    ...options,
  });
}

async function load(signal) {
  if (!catalog.value.length) {
    const response = await request(signal, 'catalog');
    if (signal.aborted) return;
    const offset = (props.batch - 1) * 5;
    catalog.value = response.features.slice(offset, offset + 5);
  }
  const result = await request(signal, feature.value.path);
  if (signal.aborted) return;
  items.value = result.items;
  usage.value = result.usage;
}

const messages = {
  400: () => t('CW_CONFIG.INVALID'),
  401: () => t('CW_CONFIG.DENIED'),
  403: () => t('CW_CONFIG.DENIED'),
  404: () => t('CW_CONFIG.GONE'),
  409: () => t('CW_CONFIG.CONFLICT'),
  429: () => t('CW_CONFIG.LIMIT'),
};

async function refresh(options) {
  writing.value = Boolean(options);
  error.value = '';
  notice.value = '';
  try {
    await run(async signal => {
      if (options) {
        const { id, ...params } = options;
        const suffix = id ? `/${id}` : '';
        await request(signal, feature.value.path + suffix, params);
        if (signal.aborted) return;
        resetForm();
        notice.value = t('CW_CONFIG.SAVED');
      }
      await load(signal);
    });
  } catch (e) {
    if (e.status === 401 || e.status === 403) {
      items.value = [];
      catalog.value = [];
      usage.value = 0;
      resetForm();
    }
    error.value = messages[e.status]?.() || t('CW_CONFIG.ERROR');
  }
}

function select(index, targetPage = 1) {
  abort();
  resetForm();
  selected.value = index;
  page.value = targetPage;
  items.value = [];
  usage.value = 0;
  refresh();
}

watch(
  [accountId, () => props.batch],
  () => {
    catalog.value = [];
    select(0);
  },
  { immediate: true }
);

function save() {
  let value;
  try {
    value = JSON.parse(payload.value);
  } catch {
    error.value = t('CW_CONFIG.INVALID');
    return;
  }
  if (editing.value) {
    refresh({
      id: editing.value.id,
      method: 'PATCH',
      body: {
        expected_version: editing.value.version,
        payload: value,
        status: state.value,
      },
    });
    return;
  }
  const body = { entity_key: entity.value, payload: value };
  const snapshot = JSON.stringify(body);
  if (snapshot !== submission?.snapshot) {
    submission = { snapshot, key: crypto.randomUUID() };
  }
  refresh({ method: 'POST', body, key: submission.key });
}

function remove(item) {
  if (deleting.value !== item.id) {
    deleting.value = item.id;
    return;
  }
  refresh({
    id: item.id,
    method: 'DELETE',
    body: { expected_version: item.version },
  });
}
</script>

<template>
  <section
    class="flex-1 overflow-y-auto p-6 text-n-slate-12"
    :aria-busy="isPending"
  >
    <h1 class="text-xl font-semibold">{{ t('CW_CONFIG.TITLE') }}</h1>
    <p class="text-sm text-n-slate-11">{{ t('CW_CONFIG.HELP') }}</p>
    <div class="my-4 flex flex-wrap gap-2">
      <Button
        v-for="(entry, index) in catalog"
        :key="entry.id"
        :label="`${entry.id} · ${entry.label}`"
        :variant="selected === index ? 'solid' : 'outline'"
        :aria-pressed="selected === index"
        :disabled="isPending && writing"
        @click="select(index)"
      />
    </div>
    <p v-if="isPending" role="status">{{ t('CW_CONFIG.LOADING') }}</p>
    <p v-if="notice" role="status">{{ notice }}</p>
    <p v-if="error" role="alert" class="text-n-ruby-11">{{ error }}</p>
    <Button
      v-if="error"
      :label="t('CW_CONFIG.RELOAD')"
      :disabled="isPending"
      @click="select(selected, page)"
    />
    <template v-if="feature">
      <h2 class="my-3 text-lg font-medium">{{ feature.label }}</h2>
      <a
        v-if="feature.id === 'R21-F19'"
        class="underline"
        :href="'/app/accounts/' + accountId + '/chartwebprem/contact-imports'"
      >
        <span>{{ t('IMPORT_FLOW.FOCUS') }}</span>
      </a>
      <component
        :is="operationPanel"
        v-if="operationPanel"
        :key="accountId + '-' + feature.id"
        :account-id="accountId"
      />
      <p>{{ t('CW_CONFIG.USAGE', { usage }) }}</p>
      <p v-if="!isPending && !error && !items.length">
        {{ t('CW_CONFIG.EMPTY') }}
      </p>
      <ul class="divide-y divide-n-weak">
        <li
          v-for="item in items"
          :key="item.id"
          class="flex flex-wrap items-center gap-3 py-3"
        >
          <span class="grow break-all">{{ item.entity_key }}</span>
          <span>{{ t('CW_CONFIG.VERSION', { version: item.version }) }}</span>
          <span>{{
            item.status === 'active'
              ? t('CW_CONFIG.ACTIVE')
              : t('CW_CONFIG.DEGRADED')
          }}</span>
          <Button
            sm
            faded
            :label="t('CW_CONFIG.EDIT')"
            :disabled="isPending"
            @click="edit(item)"
          />
          <Button
            sm
            ruby
            :label="
              deleting === item.id
                ? t('CW_CONFIG.CONFIRM')
                : t('CW_CONFIG.DELETE')
            "
            :disabled="isPending"
            @click="remove(item)"
          />
          <Button
            v-if="deleting === item.id"
            sm
            ghost
            :label="t('CW_CONFIG.CANCEL')"
            @click="deleting = null"
          />
          <SlaAlerts
            v-if="feature.id === 'R21-F54' && item.status === 'active'"
            :item="item"
            :account-id="accountId"
            :feature="feature"
          />
          <TicketOperation
            v-if="feature.operation && item.status === 'active'"
            :item="item"
            :account-id="accountId"
            :feature="feature"
          />
        </li>
      </ul>
      <div class="flex gap-3">
        <Button
          v-if="page > 1"
          :disabled="isPending"
          :label="t('CW_CONFIG.PREVIOUS')"
          @click="select(selected, page - 1)"
        />
        <Button
          v-if="items.length === 50"
          :disabled="isPending"
          :label="t('CW_CONFIG.NEXT')"
          @click="select(selected, page + 1)"
        />
      </div>
      <form class="mt-6 max-w-2xl" @submit.prevent="save">
        <fieldset class="flex flex-col gap-3" :disabled="isPending">
          <label>
            {{ t('CW_CONFIG.KEY') }}
            <input
              v-model.trim="entity"
              type="text"
              maxlength="80"
              required
              :readonly="!!editing"
            />
          </label>
          <label>
            {{ t('CW_CONFIG.JSON') }}
            <textarea v-model="payload" required rows="6" class="font-mono" />
          </label>
          <label v-if="editing">
            {{ t('CW_CONFIG.STATUS') }}
            <select v-model="state">
              <option value="active">{{ t('CW_CONFIG.ACTIVE') }}</option>
              <option value="degraded">{{ t('CW_CONFIG.DEGRADED') }}</option>
            </select>
          </label>
          <div class="flex gap-2">
            <Button
              type="submit"
              :label="editing ? t('CW_CONFIG.SAVE') : t('CW_CONFIG.CREATE')"
            />
            <Button
              v-if="editing"
              type="button"
              faded
              :label="t('CW_CONFIG.CANCEL')"
              @click="resetForm"
            />
          </div>
        </fieldset>
      </form>
    </template>
  </section>
</template>
