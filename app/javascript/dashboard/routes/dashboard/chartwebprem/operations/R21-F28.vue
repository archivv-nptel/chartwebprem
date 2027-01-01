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
const sources = ref([]);
const seed = ref(null);
const hops = ref(2);
const result = ref(null);
const error = ref('');

async function execute(search = false) {
  if (isPending.value) return;
  result.value = null;
  error.value = '';
  try {
    await run(async signal => {
      const options = {
        accountId: props.accountId,
        signal,
        path: 'lightrag-graph/context',
      };
      if (search) {
        options.method = 'POST';
        options.body = {
          schema_version: 1,
          seed_article_id: seed.value,
          max_hops: hops.value,
        };
      }
      const data = await configurationRequest(options);
      if (signal.aborted) return;
      if (search) result.value = data;
      else {
        sources.value = data.items;
        seed.value = data.items[0]?.id ?? null;
      }
    });
  } catch (e) {
    sources.value = [];
    seed.value = null;
    if ([401, 403].includes(e.status)) error.value = t('RAG_CONTEXT.DENIED');
    else if ([404, 409].includes(e.status))
      error.value = t('RAG_CONTEXT.CHANGED');
    else error.value = t('RAG_CONTEXT.FAILED');
  }
}
onMounted(() => execute());
</script>

<template>
  <section class="grid gap-3 p-4 border rounded-lg border-n-weak">
    <h3>{{ t('RAG_CONTEXT.TITLE') }}</h3>
    <p v-if="isPending" role="status">{{ t('RAG_CONTEXT.LOADING') }}</p>
    <p v-if="error" role="alert">{{ error }}</p>
    <button type="button" :disabled="isPending" @click="execute()">
      {{ t('RAG_CONTEXT.REFRESH') }}
    </button>
    <p v-if="!isPending && !error && !sources.length">
      {{ t('RAG_CONTEXT.EMPTY') }}
    </p>
    <form
      v-if="sources.length"
      class="grid gap-2"
      @submit.prevent="execute(true)"
    >
      <label>
        {{ t('RAG_CONTEXT.SEED') }}
        <select v-model="seed" :disabled="isPending" @change="result = null">
          <option v-for="row in sources" :key="row.id" :value="row.id">
            {{ row.title }}
          </option>
        </select>
      </label>
      <label>
        {{ t('RAG_CONTEXT.HOPS') }}
        <input
          v-model.number="hops"
          required
          type="number"
          min="1"
          max="3"
          :disabled="isPending"
          @input="result = null"
        />
      </label>
      <button type="submit" :disabled="isPending">
        {{ t('RAG_CONTEXT.SEARCH') }}
      </button>
    </form>
    <div v-if="result" aria-live="polite">
      <p v-if="result.degraded_mode">{{ t('RAG_CONTEXT.DEGRADED') }}</p>
      <p v-if="!result.citations.length">{{ t('RAG_CONTEXT.NONE') }}</p>
      <ol>
        <li v-for="(item, index) in result.citations" :key="item.source.id">
          {{
            t('RAG_CONTEXT.CITE', {
              title: item.source.title,
              id: item.source.id,
              depth: result.nodes[index].hop,
            })
          }}
        </li>
      </ol>
    </div>
  </section>
</template>
