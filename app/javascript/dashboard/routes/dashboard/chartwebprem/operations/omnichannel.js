export default {
  collection: 'messages',
  fields: [
    {
      name: 'channel',
      values: ['web', 'whatsapp', 'email'],
      initial: 'web',
      immutable: true,
    },
    { name: 'body', large: true },
  ],
  label: item => [item.channel, item.body].join(' · '),
  async prepare(input) {
    const bytes = new TextEncoder().encode(input.body);
    const digest = await crypto.subtle.digest('SHA-256', bytes);
    input.expected_sha256 = Array.from(new Uint8Array(digest), byte =>
      byte.toString(16).padStart(2, '0')
    ).join('');
  },
};
