<script setup>
import LiveSession from 'shared/components/LiveSession.vue';
import { API } from 'widget/helpers/axios';

async function send(event, current, mode, key, signal) {
  const base = '/api/v1/widget/voice_sessions';
  const query = window.location.search;
  if (event === 'refresh')
    return (await API.get(base + query, { signal })).data;
  const join = event === 'join';
  const path = [base, current.id, join ? 'join' : 'respond_to_invitation'].join(
    '/'
  );
  const body = { schema_version: 1 };
  if (!join)
    Object.assign(body, {
      event,
      mode: current.mode,
      expected_version: current.version,
    });
  return (await API.post(path + query, body, { signal })).data;
}
</script>

<template>
  <LiveSession :send="send" />
</template>
