# Voice sessions

Part of #1 (R21-F29). Both voice-tts and r02-multilingual-tts-r10-voice-command-mode expose the sessions resource below /api/v2/chartwebprem. The Batch 6 dashboard uses authenticated account requests. An active administrator may list, play or delete only their own sessions. Store credentials in the deployment secret manager.

## Enable and roll back

Keep CHARTWEBPREM_SIGNING_SECRET stable. It derives separate operator keys for encryption and confirmation. Migrate existing encrypted sessions before rotating this secret. Set CHARTWEBPREM_R02_URL and CHARTWEBPREM_R10_URL to trusted HTTPS endpoints without user information, queries or fragments. Set CHARTWEBPREM_R02_TOKEN_<account_id> and CHARTWEBPREM_R10_TOKEN_<account_id> separately for each permitted tenant. Use at least 32 printable non-space characters. Set CHARTWEBPREM_VOICE_ENABLED to true to permit outbound audio requests. Unset it to stop new provider calls and preserve the text fallback. To remove the panel and endpoints, roll back the application release. No data migration is required.

## Contract and delivery

Each new utterance has an Idempotency-Key. The existing PostgreSQL operations repository commits ciphertext, an operator-bound receipt, usage and the audit change together. The same key cannot change text or ownership. A deleted session leaves its receipt. Retrying after a lost response uses the original key. Plaintext remains visible only to the authorized creator and is sent to R02 on explicit playback. Provider access must meet the tenant's data-processing policy.

R02 receives contracts.audio.tts.http.v1, the session and tenant IDs, text, locale, a deterministic request ID, pcm16 and a 24 kHz sample rate. Return mono network-order audio/L16 with rate=24000 and channels=1. Audio is limited to one minute. Each NDJSON packet contains base64 PCM, followed by a done frame or an availability error. Disable proxy response buffering for this path. Stopping closes the browser audio context and aborts the fetch.

R10 receives contracts.audio.command.http.v1, a bounded Ogg or WebM Opus clip, Silero endpointing selection and the play, stop and delete allowlist. It must return exactly contract, tenant_id, session_id, request_id, vad, intent and confidence. The service checks these bindings and requires confidence of at least 0.85. Clips are not persisted. No recognized command executes before explicit confirmation. A signed confirmation expires after 45 seconds and is bound to operator, tenant, session and version. A version change invalidates older proofs. On conflict reload the list before acting again.

## Release checks

Connection timeout is two seconds. Reads time out after five seconds and writes after three. Test the deployment endpoints with separate tenants, including revocation, interruption, malformed provider responses and a duplicate confirmation after reconnect. Verify R10 uses Silero, provider idempotency is honored and time to first audio stays under 220 ms on the release network. Do not place credentials or customer audio in test artifacts.
