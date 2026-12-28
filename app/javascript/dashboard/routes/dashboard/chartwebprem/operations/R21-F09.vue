<script setup>
import { onMounted, reactive, ref } from 'vue';
import { useI18n } from 'vue-i18n';
import { useAbortableRequest } from 'dashboard/composables/useAbortableRequest';
import { configurationRequest } from '../configuration';

const props = defineProps({
  accountId: { type: [String, Number], required: true },
});
const { t } = useI18n();
const { run, isPending } = useAbortableRequest();
const path = 'rebac-isolation/previews';
const form = reactive({
  subject: '',
  relation: '',
  object_type: '',
  object_id: '',
});
const state = ref(null);
const result = ref('');
const error = ref('');
let submission;

function failure(status) {
  if (status === 401 || status === 403) {
    state.value = null;
    return t('R22_PREVIEW.DENIED');
  }
  if (status === 400) return t('R22_PREVIEW.INVALID');
  if (status === 409 || status === 404) return t('R22_PREVIEW.CONFLICT');
  return t('R22_PREVIEW.FAILED');
}

async function execute(action, item) {
  if (isPending.value) return;
  result.value = '';
  error.value = '';
  try {
    await run(async signal => {
      const request = args =>
        configurationRequest({ accountId: props.accountId, signal, ...args });
      const body = { schema_version: 1, ...form };
      if (action === 'test') {
        const decision = await request({
          path: path + '/check',
          method: 'POST',
          body,
        });
        if (!signal.aborted)
          result.value = decision.allowed
            ? t('R22_PREVIEW.MATCH')
            : t('R22_PREVIEW.DENY');
        return;
      }
      if (action === 'save') {
        const snapshot = JSON.stringify(body);
        if (submission?.snapshot !== snapshot)
          submission = { snapshot, key: crypto.randomUUID() };
        await request({ path, method: 'POST', body, key: submission.key });
        submission = null;
      }
      if (action === 'delete') {
        await request({
          path: path + '/' + item.id,
          method: 'DELETE',
          body: { schema_version: 1, expected_version: item.version },
        });
      }
      if (signal.aborted) return;
      const data = await request({ path });
      if (!signal.aborted) state.value = data;
    });
  } catch (e) {
    error.value = failure(e.status);
  }
}
onMounted(() => execute());
</script>

<template>
  <section
    class="mb-6 rounded-xl border border-n-weak bg-n-solid-1 p-4"
    :aria-busy="isPending"
  >
    <h3 class="font-semibold">{{ t('R22_PREVIEW.TITLE') }}</h3>
    <p class="text-sm text-n-slate-11">{{ t('R22_PREVIEW.EXPLANATION') }}</p>
    <p v-if="isPending" role="status">{{ t('R22_PREVIEW.LOADING') }}</p>
    <p v-if="error" role="alert">{{ error }}</p>
    <button
      type="button"
      class="my-2 underline"
      :disabled="isPending"
      @click="execute()"
    >
      {{ t('R22_PREVIEW.REFRESH') }}
    </button>
    <fieldset v-if="state" :disabled="isPending">
      <p>
        {{ state.enforced ? t('R22_PREVIEW.LIVE') : t('R22_PREVIEW.LOCAL') }}
      </p>
      <form
        class="grid gap-3 md:grid-cols-2"
        @submit.prevent="execute('save')"
        @input="result = ''"
      >
        <label>
          <span>{{ t('R22_PREVIEW.SUBJECT') }}</span>
          <input v-model="form.subject" maxlength="128" required />
        </label>
        <label>
          <span>{{ t('R22_PREVIEW.RELATION') }}</span>
          <input v-model="form.relation" maxlength="128" required />
        </label>
        <label>
          <span>{{ t('R22_PREVIEW.TYPE') }}</span>
          <input v-model="form.object_type" maxlength="128" required />
        </label>
        <label>
          <span>{{ t('R22_PREVIEW.ID') }}</span>
          <input v-model="form.object_id" maxlength="128" required />
        </label>
        <button
          type="submit"
          class="rounded-lg bg-n-brand px-3 py-2 text-white"
        >
          {{ t('R22_PREVIEW.ADD') }}
        </button>
        <button type="button" class="underline" @click="execute('test')">
          {{ t('R22_PREVIEW.TRY') }}
        </button>
      </form>
      <p v-if="result" role="status" class="my-2 font-medium">{{ result }}</p>
      <p v-if="!state.policies.length">{{ t('R22_PREVIEW.EMPTY') }}</p>
      <ul class="mt-3 divide-y divide-n-weak">
        <li
          v-for="item in state.policies"
          :key="item.id"
          class="flex items-center justify-between gap-4 py-2"
        >
          <span class="break-all">{{
            [
              item.payload.tuple.subject,
              item.payload.tuple.relation,
              item.payload.tuple.object_type,
              item.payload.tuple.object_id,
            ].join(' · ')
          }}</span>
          <button
            type="button"
            class="underline"
            @click="execute('delete', item)"
          >
            {{ t('R22_PREVIEW.DELETE') }}
          </button>
        </li>
      </ul>
    </fieldset>
  </section>
</template>
