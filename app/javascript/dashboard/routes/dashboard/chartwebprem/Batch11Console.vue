<script setup>
import { ref, computed, onMounted } from 'vue';

const FEATURES = [
  {
    id: 'R21-F51',
    label: 'Revenue-Tier & Renewal-Aware SLA',
    endpoint: '/api/v2/chartwebprem/revenue-sla-engine',
    alias: '/api/v2/chartwebprem/r26-revenue-tier-renewal-aware-sla-engine',
    defaultPayload: JSON.stringify(
      {
        account_external_id: 'org-acme-vip',
        arr_tier: 'enterprise',
        days_to_renewal: 30,
      },
      null,
      2
    ),
  },
  {
    id: 'R21-F52',
    label: 'Follow-the-Sun Business-Hours SLA Clock',
    endpoint: '/api/v2/chartwebprem/business-hours-sla-clock',
    alias: '/api/v2/chartwebprem/follow-the-sun-holiday-shift-business-hours-sla-clock',
    defaultPayload: JSON.stringify(
      {
        ticket_id: 'T-5201',
        timezone: 'Asia/Kolkata',
        total_elapsed_minutes: 90,
        paused_minutes: 45,
        pause_reason: 'holiday',
        sla_target_minutes: 60,
      },
      null,
      2
    ),
  },
  {
    id: 'R21-F53',
    label: 'Skills, Language & Capacity Routing',
    endpoint: '/api/v2/chartwebprem/skills-routing-engine',
    alias: '/api/v2/chartwebprem/skills-language-capacity-weighted-routing-engine',
    defaultPayload: JSON.stringify(
      {
        ticket_id: 'T-5301',
        required_language: 'ar',
        required_skills: ['billing'],
        queue_age_minutes: 20,
        candidates: [
          { agent_id: 'ag-1', languages: ['en'], skills: ['general'], active_load: 1, max_capacity: 5 },
          { agent_id: 'ag-2', languages: ['ar', 'en'], skills: ['billing'], active_load: 2, max_capacity: 5 },
        ],
      },
      null,
      2
    ),
  },
  {
    id: 'R21-F54',
    label: 'Predictive SLA Breach & Auto-Swarm',
    endpoint: '/api/v2/chartwebprem/predictive-sla-swarm',
    alias: '/api/v2/chartwebprem/predictive-sla-breach-auto-swarm-escalation',
    defaultPayload: JSON.stringify(
      {
        ticket_id: 'T-5401',
        minutes_remaining: 12,
        predicted_breach_probability: 0.85,
        alert_window_minutes: 15,
        manager_id: 'mgr-1',
      },
      null,
      2
    ),
  },
  {
    id: 'R21-F55',
    label: 'Zero-Markup Meta WhatsApp Optimizer',
    endpoint: '/api/v2/chartwebprem/whatsapp-cost-optimizer',
    alias: '/api/v2/chartwebprem/zero-markup-meta-whatsapp-business-cost-optimizer',
    defaultPayload: JSON.stringify(
      {
        phone_e164: '+919876543210',
        category: 'utility',
        template_body: 'Hi {{1}}, your ticket {{2}} has been updated.',
        hours_since_customer_msg: 4.5,
        customer_opted_in: true,
      },
      null,
      2
    ),
  },
];

const activeFeatureId = ref('R21-F51');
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
        <h1 class="text-2xl font-semibold">Chartwebprem Production Console (Batch 11)</h1>
        <p class="text-sm text-slate-600">
          Authenticated CRUD control plane for R21-F51 through R21-F55 (55 / 80 Roadmap Features)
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

    <nav class="flex flex-wrap gap-2" aria-label="Batch 11 Features">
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
