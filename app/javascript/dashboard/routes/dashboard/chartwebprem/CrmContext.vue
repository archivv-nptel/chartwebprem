<script setup>
import { computed, ref, watch, onScopeDispose } from 'vue';
import { useI18n } from 'vue-i18n';
import { useAccount } from 'dashboard/composables/useAccount';
import { useAdmin } from 'dashboard/composables/useAdmin';
import { useAbortableRequest } from 'dashboard/composables/useAbortableRequest';
import { configurationRequest } from './configuration';

const props = defineProps({
  conversationId: { type: [Number, String], required: true },
});
const { t } = useI18n();
const { isAdmin } = useAdmin();
const { accountId } = useAccount();
const { run, abort, isPending } = useAbortableRequest();
const snapshot = ref(null);
const notice = ref('');
const statusText = computed(
  () =>
    ({
      DENIED: t('CW_CRM.DENIED'),
      FAILED: t('CW_CRM.FAILED'),
      STALE: t('CW_CRM.STALE'),
      MISSING: t('CW_CRM.MISSING'),
    })[notice.value]
);
let generation = 0;
let expiry;
const revenue = computed(() => {
  const facts = snapshot.value?.facts;
  if (!facts?.currency || facts.annual_revenue_minor == null) return '';
  const format = new Intl.NumberFormat(undefined, {
    style: 'currency',
    currency: facts.currency,
  });
  return format.format(
    facts.annual_revenue_minor /
      10 ** format.resolvedOptions().maximumFractionDigits
  );
});

function reset(message = '') {
  generation += 1;
  clearTimeout(expiry);
  abort();
  snapshot.value = null;
  notice.value = message;
}

async function load() {
  reset();
  const request = generation;
  try {
    const data = await run(signal =>
      configurationRequest({
        accountId: accountId.value,
        path:
          'crm-sidebar/profiles/conversations/' +
          encodeURIComponent(props.conversationId),
        signal,
      })
    );
    if (request !== generation || !data) return;
    const ttl = (data.observed_at + 300) * 1000 - Date.now();
    if (ttl <= 0) {
      reset('STALE');
      return;
    }
    snapshot.value = data;
    expiry = setTimeout(() => reset('STALE'), ttl);
  } catch (error) {
    if (request !== generation) return;
    const messages = {
      401: 'DENIED',
      403: 'DENIED',
      404: 'MISSING',
      409: 'STALE',
    };
    notice.value = messages[error.status] || 'FAILED';
  }
}
watch([accountId, isAdmin, () => props.conversationId], () => reset(), {
  flush: 'sync',
});
onScopeDispose(() => reset());
</script>

<template>
  <div>
    <section v-if="isAdmin" class="px-4 py-2 text-sm" :aria-busy="isPending">
      <button
        type="button"
        class="text-n-brand"
        :disabled="isPending"
        @click="load"
      >
        {{ snapshot || notice ? t('CW_CRM.REFRESH') : t('CW_CRM.OPEN') }}
      </button>
      <p v-if="isPending" role="status">{{ t('CW_CRM.LOADING') }}</p>
      <p v-else-if="notice" role="alert">{{ statusText }}</p>
      <div v-else-if="snapshot" role="status">
        <strong>{{ snapshot.company }}</strong>
        <p>
          {{
            t('CW_CRM.AS_OF', {
              time: new Date(snapshot.observed_at * 1000).toLocaleString(),
            })
          }}
        </p>
        <dl>
          <template v-if="snapshot.facts.tier">
            <dt>{{ t('CW_CRM.TIER') }}</dt>
            <dd>{{ snapshot.facts.tier }}</dd>
          </template>
          <template v-if="snapshot.facts.lifecycle">
            <dt>{{ t('CW_CRM.LIFECYCLE') }}</dt>
            <dd>{{ snapshot.facts.lifecycle }}</dd>
          </template>
          <template v-if="revenue">
            <dt>{{ t('CW_CRM.REVENUE') }}</dt>
            <dd>{{ revenue }}</dd>
          </template>
        </dl>
      </div>
    </section>
  </div>
</template>
