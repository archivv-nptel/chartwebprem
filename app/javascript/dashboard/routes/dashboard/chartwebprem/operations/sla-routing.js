export default {
  collection: 'policies',
  fields: [
    { name: 'name' },
    {
      name: 'priority',
      values: ['low', 'medium', 'high', 'critical'],
      initial: 'medium',
    },
    { name: 'first_response_minutes', numeric: true, initial: 30 },
    { name: 'resolution_minutes', numeric: true, initial: 240 },
  ],
  label: item => item.name,
  action: {
    path: 'evaluate',
    policy: true,
    request: (text, policy, start) => ({
      schema_version: 1,
      source_text: text,
      policy_id: policy,
      created_at: new Date(start).toISOString(),
    }),
    summary: ({ payload }) =>
      [
        payload.breach_state,
        payload.escalation_tier,
        payload.routing_target,
        payload.engine_mode,
      ].join(' · '),
  },
};
