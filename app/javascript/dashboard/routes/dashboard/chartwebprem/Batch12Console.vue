<script setup>
import { ref, computed, onMounted } from 'vue';

const FEATURES = [
  {
    id: 'R21-F56',
    label: 'R12 Postiz Social-DM Bridge',
    endpoint: '/api/v2/chartwebprem/social-dm-bridge',
    alias: '/api/v2/chartwebprem/r12-postiz-bidirectional-social-dm-escalation-bridge',
    defaultPayload: JSON.stringify(
      {
        platform: 'x',
        social_handle: '@angry_buyer',
        post_excerpt: 'Checkout failed twice on mobile!',
        intent_class: 'support',
        thread_lock_owner: 'r21_support',
      },
      null,
      2
    ),
  },
  {
    id: 'R21-F57',
    label: 'Transactional Email Edge Bridge',
    endpoint: '/api/v2/chartwebprem/email-edge-bridge',
    alias: '/api/v2/chartwebprem/transactional-email-edge-bridge-r25-thread-de-duper',
    defaultPayload: JSON.stringify(
      {
        message_id: '<msg-5701@acme.io>',
        in_reply_to: '<msg-5700@acme.io>',
        sender_email: 'ops@acme.io',
        subject: 'Re: Invoice #991',
        dmarc_pass: true,
        dkim_pass: true,
        auto_submitted: 'no',
      },
      null,
      2
    ),
  },
  {
    id: 'R21-F58',
    label: 'Proactive Outage Banners',
    endpoint: '/api/v2/chartwebprem/outage-banner-deflection',
    alias: '/api/v2/chartwebprem/in-app-proactive-outage-banners-incident-deflection',
    defaultPayload: JSON.stringify(
      {
        incident_key: 'INC-2026-091',
        org_scope: 'org-acme',
        severity: 'major',
        banner_message: 'We are investigating elevated EU checkout latency.',
        admin_confirmed: true,
        deflected_ticket_count: 142,
      },
      null,
      2
    ),
  },
  {
    id: 'R21-F59',
    label: 'Voice-Agent Warm Handoff',
    endpoint: '/api/v2/chartwebprem/voice-warm-handoff',
    alias: '/api/v2/chartwebprem/r27-livekit-webrtc-sip-voice-agent-to-human-warm-handoff',
    defaultPayload: JSON.stringify(
      {
        call_session_id: 'lk-call-5901',
        target_agent_id: 'agent-voice-1',
        live_call_summary: 'Caller verified identity; requesting enterprise seat expansion.',
        transport: 'webrtc',
        recording_consent_chime_played: true,
      },
      null,
      2
    ),
  },
  {
    id: 'R21-F60',
    label: 'Multilingual Voice & Chat Translation',
    endpoint: '/api/v2/chartwebprem/multilingual-translation',
    alias: '/api/v2/chartwebprem/live-real-time-multilingual-voice-chat-translation',
    defaultPayload: JSON.stringify(
      {
        conversation_id: 'conv-6001',
        channel: 'chat',
        source_lang: 'es',
        target_lang: 'en',
        original_text: 'Mi cuenta de Meridian Pro necesita SSO.',
        brand_glossary_terms: ['Meridian Pro', 'SSO'],
        show_original_toggle: true,
      },
      null,
      2
    ),
  },
];

const activeFeatureId = ref('R21-F56');
const items = ref([]);
const loading = ref(false);
const errorMessage = ref('');
const statusMessage = ref('');
const createPayloadText = ref(FEATURES[0].defaultPayload);
const editingId = ref(null);
const editingVersion = ref(1);
const editPayloadText = ref('');

const activeFeature = computed(() =>
  FEATURES.find(f => f.id === activeFeatureId.value) || FEATURES[0]
);

function buildAuthHeaders(includeIdempotency = false) {
  const headers = {
    'Content-Type': 'application/json',
    Accept: 'application/json',
  };
  const token = window.localStorage?.getItem('auth_data_access_token');
  if (token) {
    headers.Authorization = `Bearer ${token}`;
  }
  if (includeIdempotency) {
    headers['Idempotency-Key'] = `${activeFeatureId.value}-${Date.now()}-${Math.random().toString(36).slice(2, 10)}`;
  }
  return headers;
}

async function fetchItems() {
  loading.value = true;
  errorMessage.value = '';
  try {
    const resp = await fetch(activeFeature.value.endpoint, {
      method: 'GET',
      credentials: 'same-origin',
      headers: buildAuthHeaders(false),
    });
    const data = await resp.json();
    if (!resp.ok) {
      throw new Error(data.error || `HTTP ${resp.status}`);
    }
    items.value = data.items || [];
  } catch (err) {
    errorMessage.value = err.message || 'Failed to load records';
    items.value = [];
  } finally {
    loading.value = false;
  }
}

function selectFeature(featureId) {
  activeFeatureId.value = featureId;
  editingId.value = null;
  statusMessage.value = '';
  createPayloadText.value = activeFeature.value.defaultPayload;
  fetchItems();
}

async function createItem() {
  errorMessage.value = '';
  statusMessage.value = '';
  try {
    const body = JSON.parse(createPayloadText.value);
    const resp = await fetch(activeFeature.value.endpoint, {
      method: 'POST',
      credentials: 'same-origin',
      headers: buildAuthHeaders(true),
      body: JSON.stringify(body),
    });
    const data = await resp.json();
    if (!resp.ok) {
      throw new Error(data.error || `HTTP ${resp.status}`);
    }
    statusMessage.value = `Created ${activeFeatureId.value} record (${data.record?.id || 'ok'})`;
    await fetchItems();
  } catch (err) {
    errorMessage.value = err.message || 'Create failed';
  }
}

function startEdit(item) {
  editingId.value = item.id;
  editingVersion.value = item.version || 1;
  editPayloadText.value = JSON.stringify(item.payload || {}, null, 2);
}

async function saveEdit() {
  if (!editingId.value) return;
  errorMessage.value = '';
  statusMessage.value = '';
  try {
    const body = {
      ...JSON.parse(editPayloadText.value),
      expected_version: editingVersion.value,
    };
    const resp = await fetch(`${activeFeature.value.endpoint}/${editingId.value}`, {
      method: 'PATCH',
      credentials: 'same-origin',
      headers: buildAuthHeaders(false),
      body: JSON.stringify(body),
    });
    const data = await resp.json();
    if (!resp.ok) {
      throw new Error(data.error || `HTTP ${resp.status}`);
    }
    statusMessage.value = `Updated record ${editingId.value} to version ${data.record?.version || editingVersion.value + 1}`;
    editingId.value = null;
    await fetchItems();
  } catch (err) {
    errorMessage.value = err.message || 'Update failed';
  }
}

async function deleteItem(id) {
  errorMessage.value = '';
  statusMessage.value = '';
  try {
    const resp = await fetch(`${activeFeature.value.endpoint}/${id}`, {
      method: 'DELETE',
      credentials: 'same-origin',
      headers: buildAuthHeaders(false),
    });
    const data = await resp.json();
    if (!resp.ok) {
      throw new Error(data.error || `HTTP ${resp.status}`);
    }
    statusMessage.value = `Deleted record ${id}`;
    await fetchItems();
  } catch (err) {
    errorMessage.value = err.message || 'Delete failed';
  }
}

onMounted(fetchItems);
</script>

<template>
  <section class="p-6 max-w-6xl mx-auto space-y-6">
    <header class="flex items-center justify-between border-b pb-4">
      <div>
        <h1 class="text-2xl font-semibold">Chartwebprem Production Console (Batch 12)</h1>
        <p class="text-sm text-slate-600">
          Authenticated CRUD control plane for R21-F56 through R21-F60 (60 / 80 Roadmap Features)
        </p>
      </div>
      <button
        type="button"
        class="px-3 py-1.5 rounded bg-slate-800 text-white text-sm"
        @click="fetchItems"
      >
        Refresh
      </button>
    </header>

    <nav class="flex flex-wrap gap-2" aria-label="Batch 12 Features">
      <button
        v-for="feature in FEATURES"
        :key="feature.id"
        type="button"
        class="px-3 py-2 rounded text-sm font-medium border"
        :class="
          feature.id === activeFeatureId
            ? 'bg-blue-600 text-white border-blue-600'
            : 'bg-white text-slate-700 border-slate-300'
        "
        @click="selectFeature(feature.id)"
      >
        {{ feature.id }} · {{ feature.label }}
      </button>
    </nav>

    <div v-if="errorMessage" class="p-3 rounded bg-red-50 border border-red-200 text-red-700 text-sm">
      {{ errorMessage }}
    </div>
    <div v-if="statusMessage" class="p-3 rounded bg-emerald-50 border border-emerald-200 text-emerald-700 text-sm">
      {{ statusMessage }}
    </div>

    <div class="grid grid-cols-1 lg:grid-cols-2 gap-6">
      <div class="border rounded-lg p-4 space-y-3 bg-white">
        <h2 class="text-lg font-medium">Create {{ activeFeature.id }} Record</h2>
        <p class="text-xs text-slate-500">
          Endpoint: <code>{{ activeFeature.endpoint }}</code> (alias: <code>{{ activeFeature.alias }}</code>)
        </p>
        <textarea
          v-model="createPayloadText"
          rows="10"
          class="w-full font-mono text-xs border rounded p-2"
        />
        <button
          type="button"
          class="px-4 py-2 rounded bg-blue-600 text-white text-sm font-medium"
          @click="createItem"
        >
          Create Record
        </button>
      </div>

      <div class="border rounded-lg p-4 space-y-3 bg-white">
        <h2 class="text-lg font-medium">Persisted Records ({{ items.length }})</h2>
        <p v-if="loading" class="text-sm text-slate-500">Loading records...</p>
        <p v-else-if="!items.length" class="text-sm text-slate-500">No records yet for this tenant.</p>

        <ul v-else class="space-y-3">
          <li v-for="item in items" :key="item.id" class="border rounded p-3 space-y-2">
            <div class="flex items-center justify-between text-xs text-slate-600">
              <span class="font-mono">{{ item.id }}</span>
              <span>v{{ item.version }} · {{ item.status }}</span>
            </div>
            <pre class="text-xs bg-slate-50 p-2 rounded overflow-x-auto">{{ JSON.stringify(item.payload, null, 2) }}</pre>
            <div class="flex gap-2">
              <button
                type="button"
                class="px-2.5 py-1 rounded bg-amber-500 text-white text-xs"
                @click="startEdit(item)"
              >
                Edit (Optimistic Lock)
              </button>
              <button
                type="button"
                class="px-2.5 py-1 rounded bg-red-600 text-white text-xs"
                @click="deleteItem(item.id)"
              >
                Delete
              </button>
            </div>
          </li>
        </ul>

        <div v-if="editingId" class="border-t pt-3 space-y-2">
          <h3 class="text-sm font-medium">Editing {{ editingId }} (expected_version={{ editingVersion }})</h3>
          <textarea
            v-model="editPayloadText"
            rows="8"
            class="w-full font-mono text-xs border rounded p-2"
          />
          <div class="flex gap-2">
            <button
              type="button"
              class="px-3 py-1.5 rounded bg-emerald-600 text-white text-xs"
              @click="saveEdit"
            >
              Save Update
            </button>
            <button
              type="button"
              class="px-3 py-1.5 rounded bg-slate-200 text-slate-800 text-xs"
              @click="editingId = null"
            >
              Cancel
            </button>
          </div>
        </div>
      </div>
    </div>
  </section>
</template>
