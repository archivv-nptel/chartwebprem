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
const path = 'sso-scim/bindings';
const rows = ref([]);
const error = ref('');
const canEdit = ref(false);
const selected = ref(null);
const confirming = ref(null);
const user = ref('');
const provider = ref('oidc');
const issuer = ref('');
const subject = ref('');
const mappings = ref([]);
let submission;

function reset(item = null) {
  selected.value = item;
  confirming.value = null;
  submission = null;
  subject.value = '';
  user.value = item?.user_id ?? '';
  issuer.value = item?.issuer ?? '';
  provider.value = item?.provider ?? 'oidc';
  mappings.value = Object.entries(item?.group_mappings ?? { '': 'viewer' }).map(
    ([group, role]) => ({ group, role })
  );
}

function report(e) {
  if ([401, 403].includes(e.status)) {
    reset();
    rows.value = [];
    canEdit.value = false;
    return t('SCIM_OPS.DENIED');
  }
  if ([404, 409].includes(e.status)) {
    reset();
    return t('SCIM_OPS.CONFLICT');
  }
  if (e.status === 400) return t('SCIM_OPS.INVALID');
  return t('SCIM_OPS.FAILED');
}

async function execute(options) {
  if (isPending.value) return;
  confirming.value = null;
  error.value = '';
  try {
    await run(async signal => {
      const request = data =>
        configurationRequest({ accountId: props.accountId, signal, ...data });
      if (options) {
        await request(options);
        if (signal.aborted) return;
        reset();
      }
      const data = await request({ path });
      if (signal.aborted) return;
      rows.value = data.items;
      canEdit.value = true;
    });
  } catch (e) {
    error.value = report(e);
  }
}

function save() {
  const pairs = mappings.value.map(entry => [entry.group.trim(), entry.role]);
  const groups = Object.fromEntries(pairs);
  if (Object.keys(groups).length !== pairs.length) {
    error.value = t('SCIM_OPS.INVALID');
    return;
  }
  const body = { schema_version: 1, group_mappings: groups };
  if (selected.value) {
    body.expected_version = selected.value.version;
    execute({ method: 'PATCH', path: path + '/' + selected.value.id, body });
    return;
  }
  Object.assign(body, {
    provider: provider.value,
    issuer: issuer.value.trim(),
    external_id: subject.value.trim(),
    user_id: user.value,
  });
  const snapshot = JSON.stringify(body);
  if (submission?.snapshot !== snapshot)
    submission = { snapshot, key: crypto.randomUUID() };
  execute({ method: 'POST', path, key: submission.key, body });
}

function remove(row) {
  execute({
    path: path + '/' + row.id,
    method: 'DELETE',
    body: { schema_version: 1, expected_version: row.version },
  });
}

onMounted(() => {
  reset();
  execute();
});
</script>

<template>
  <section class="grid gap-3 p-4 border rounded-lg border-n-weak">
    <h3>{{ t('SCIM_OPS.TITLE') }}</h3>
    <p v-if="isPending" role="status">{{ t('SCIM_OPS.LOADING') }}</p>
    <p v-if="error" role="alert">{{ error }}</p>
    <button type="button" :disabled="isPending" @click="execute()">
      {{ t('SCIM_OPS.REFRESH') }}
    </button>
    <form v-if="canEdit" @submit.prevent="save">
      <fieldset :disabled="isPending" class="grid gap-2">
        <label>
          {{ t('SCIM_OPS.USER') }}
          <input
            v-model.number="user"
            type="number"
            required
            min="1"
            :disabled="!!selected"
          />
        </label>
        <template v-if="!selected">
          <label>
            {{ t('SCIM_OPS.PROVIDER') }}
            <select v-model="provider">
              <option value="oidc">{{ t('SCIM_OPS.OIDC') }}</option>
              <option value="saml2">{{ t('SCIM_OPS.SAML') }}</option>
            </select>
          </label>
          <label>
            {{ t('SCIM_OPS.ISSUER') }}
            <input v-model="issuer" required type="url" maxlength="512" />
          </label>
          <label>
            {{ t('SCIM_OPS.SUBJECT') }}
            <input
              v-model="subject"
              required
              maxlength="128"
              autocomplete="off"
            />
          </label>
        </template>
        <div v-for="(pair, index) in mappings" :key="index" class="flex gap-2">
          <label>
            {{ t('SCIM_OPS.GROUP') }}
            <input v-model="pair.group" required maxlength="128" />
          </label>
          <label>
            {{ t('SCIM_OPS.ROLE') }}
            <select v-model="pair.role">
              <option value="viewer">{{ t('SCIM_OPS.VIEWER') }}</option>
              <option value="editor">{{ t('SCIM_OPS.EDITOR') }}</option>
              <option value="auditor">{{ t('SCIM_OPS.AUDITOR') }}</option>
            </select>
          </label>
          <button
            v-if="mappings.length > 1"
            type="button"
            @click="mappings.splice(index, 1)"
          >
            {{ t('SCIM_OPS.DROP') }}
          </button>
        </div>
        <button
          v-if="mappings.length < 100"
          type="button"
          @click="mappings.push({ group: '', role: 'viewer' })"
        >
          {{ t('SCIM_OPS.ADD') }}
        </button>
        <button type="submit">
          {{ selected ? t('SCIM_OPS.SAVE') : t('SCIM_OPS.BIND') }}
        </button>
        <button v-if="selected" type="button" @click="reset()">
          {{ t('SCIM_OPS.CANCEL') }}
        </button>
      </fieldset>
    </form>
    <p v-if="!isPending && !error && !rows.length">{{ t('SCIM_OPS.EMPTY') }}</p>
    <article v-for="row in rows" :key="row.id" class="p-3 border-t">
      <h4>
        {{ t('SCIM_OPS.AGENT', { id: row.user_id, issuer: row.issuer }) }}
      </h4>
      <p v-if="!row.active">{{ t('SCIM_OPS.REMOVED') }}</p>
      <template v-else-if="confirming === row.id">
        <p role="alert">{{ t('SCIM_OPS.WARNING', { id: row.user_id }) }}</p>
        <button :disabled="isPending" type="button" @click="remove(row)">
          {{ t('SCIM_OPS.CONFIRM') }}
        </button>
        <button :disabled="isPending" type="button" @click="confirming = null">
          {{ t('SCIM_OPS.CANCEL') }}
        </button>
      </template>
      <template v-else>
        <ul>
          <li v-for="(role, group) in row.group_mappings" :key="group">
            {{ t('SCIM_OPS.MAPPING', { role, group }) }}
          </li>
        </ul>
        <button :disabled="isPending" type="button" @click="reset(row)">
          {{ t('SCIM_OPS.EDIT') }}
        </button>
        <button
          :disabled="isPending"
          type="button"
          @click="confirming = row.id"
        >
          {{ t('SCIM_OPS.REMOVE') }}
        </button>
      </template>
    </article>
  </section>
</template>
