<script setup>
import { ref, watch } from 'vue';
import { useI18n } from 'vue-i18n';
import { useAbortableRequest } from 'dashboard/composables/useAbortableRequest';
import { configurationRequest } from '../configuration';

const props = defineProps({
  accountId: { type: [String, Number], required: true },
});
const { t } = useI18n();
const { run, isPending, abort } = useAbortableRequest();
const statement = ref(null);
const error = ref('');
const path = 'billing-entitlements/billing';
let sessionKey = null;

function failure(status) {
  if ([401, 403, 404].includes(status)) return t('BILLING_OVERVIEW.DENIED');
  if (status === 409) return t('BILLING_OVERVIEW.CONFLICT');
  return t('BILLING_OVERVIEW.UNAVAILABLE');
}

function visitPortal(value) {
  const target = new URL(value);
  if (
    target.origin !== 'https://billing.stripe.com' ||
    target.username ||
    target.password
  ) {
    throw new Error();
  }
  window.location.assign(target.href);
}

async function load(portal = false) {
  if (isPending.value || (portal && !statement.value?.portal_available)) return;
  error.value = '';
  const accountId = props.accountId;
  try {
    if (portal) sessionKey ||= crypto.randomUUID();
    const request = portal
      ? {
          path: path + '/portal',
          method: 'POST',
          key: sessionKey,
          body: { schema_version: 1 },
        }
      : { path };
    const data = await run(signal =>
      configurationRequest({ ...request, accountId, signal })
    );
    if (!data || accountId !== props.accountId) return;
    if (portal) visitPortal(data.url);
    else statement.value = data;
  } catch (e) {
    statement.value = null;
    error.value = failure(e.status);
  }
}

watch(
  () => props.accountId,
  () => {
    abort();
    statement.value = null;
    sessionKey = null;
    load();
  },
  { immediate: true }
);
</script>

<template>
  <section class="flex flex-col gap-4" :aria-busy="isPending">
    <div class="flex flex-wrap items-center justify-between gap-2">
      <h3 class="text-lg font-semibold">{{ t('BILLING_OVERVIEW.TITLE') }}</h3>
      <button class="text-n-brand" :disabled="isPending" @click="load()">
        {{ t('BILLING_OVERVIEW.REFRESH') }}
      </button>
    </div>
    <p v-if="error" role="alert">{{ error }}</p>
    <p v-if="isPending" role="status">{{ t('BILLING_OVERVIEW.LOADING') }}</p>
    <template v-if="statement">
      <p v-if="statement.degraded" role="status">
        {{ t('BILLING_OVERVIEW.OFFLINE') }}
      </p>
      <div class="flex flex-col gap-2 rounded-xl border border-n-weak p-4">
        <div class="flex items-center gap-2">
          <h4 class="font-semibold capitalize">
            {{ t('BILLING_OVERVIEW.PLAN', { name: statement.plan.tier }) }}
          </h4>
          <span class="rounded-md bg-n-alpha-1 px-2 text-sm">{{
            statement.plan.status
          }}</span>
        </div>
        <p>
          {{
            t('BILLING_OVERVIEW.PERIOD', {
              from: statement.plan.from.slice(0, 10),
              until: statement.plan.until.slice(0, 10),
            })
          }}
        </p>
        <p>
          {{
            t('BILLING_OVERVIEW.UNITS', {
              units: statement.units,
              quota: statement.plan.quota,
            })
          }}
        </p>
        <progress
          class="w-full"
          :max="statement.plan.quota"
          :value="Math.min(statement.units, statement.plan.quota)"
          :aria-label="
            t('BILLING_OVERVIEW.UNITS', {
              units: statement.units,
              quota: statement.plan.quota,
            })
          "
        />
        <p v-if="!statement.units">{{ t('BILLING_OVERVIEW.NO_USAGE') }}</p>
        <p v-if="statement.overage_units">
          {{ t('BILLING_OVERVIEW.OVER', { units: statement.overage_units }) }}
        </p>
        <button
          v-if="statement.portal_available"
          class="self-start rounded-lg bg-n-brand px-3 py-2 text-white"
          :disabled="isPending"
          @click="load(true)"
        >
          {{ t('BILLING_OVERVIEW.MANAGE') }}
        </button>
        <p v-else>{{ t('BILLING_OVERVIEW.NO_PORTAL') }}</p>
      </div>
      <h4 class="font-medium">{{ t('BILLING_OVERVIEW.INVOICES') }}</h4>
      <p v-if="statement.invoices.length">{{ t('BILLING_OVERVIEW.NOTE') }}</p>
      <p v-else>{{ t('BILLING_OVERVIEW.NO_INVOICES') }}</p>
      <article
        v-for="bill in statement.invoices"
        :key="bill.invoice"
        class="flex flex-wrap items-center gap-3 border-b border-n-weak py-2"
      >
        <strong>{{ bill.invoice }}</strong>
        <span>{{ bill.status }}</span>
        <span>{{ t('BILLING_OVERVIEW.PAID', { amount: bill.paid }) }}</span>
        <span>{{
          t('BILLING_OVERVIEW.CREDITS', { amount: bill.credits })
        }}</span>
        <span>{{
          t('BILLING_OVERVIEW.ADJUSTED', {
            amount: bill.adjusted_total,
            currency: bill.currency.toUpperCase(),
          })
        }}</span>
      </article>
    </template>
  </section>
</template>
