# Conversation email and signed replies

An administrator opens R21-F26 in Batch 6 and supplies a conversation number and message. The server resolves the contact and inbox from the selected account. A worker on the default queue checks membership and the same destination again before sending. The dashboard supports queueing, refresh and versioned retry. Delivery records use the existing PostgreSQL operations store, ledger, signed audit chain and per-account request key.

## Deployment

Leave CHARTWEBPREM_R25_ENABLED disabled until the R25 operator confirms the sandbox exchange. Supply CHARTWEBPREM_SIGNING_SECRET, CHARTWEBPREM_R25_URL (a fixed HTTPS dispatch endpoint), CHARTWEBPREM_R25_DOMAIN_<account ID> and CHARTWEBPREM_R25_SECRET_<account ID> using secret storage. Use independent random keys of at least 32 bytes. Keep old secrets available to recover queued payloads and outstanding replies before rotating. Verify DNS signing and enforced MTA-STS at R25. Keep bodies, tokens and headers out of access logs.

Both /api/v2/chartwebprem/email-edge and /api/v2/chartwebprem/r25-branded-email-edge-inbound-reply-pipe expose /deliveries for admin access and /replies/webhook and /replies/mailbox for R25. The admin create request needs account_id in the query, Idempotency-Key in a header, and schema_version 1, conversation_id and message_text in JSON. A stale expected_version returns a conflict. Use PATCH on a delivery with schema_version 1, its current expected_version and action_type set to retry. An operator cannot supply the recipient or mark a message delivered.

## Provider handoff

R25 must deduplicate requests by the delivery UUID and return the same signed receipt after a lost response. Verify contracts.download.rpc.v1 against the owner before enabling. Sign the compact JSON array of direction, Unix timestamp string and exact body string using HMAC-SHA256 and the account secret. Send hexadecimal X-R25-Signature and X-R25-Timestamp. The timestamp window is five minutes. Directions are dispatch, receipt, webhook and mailbox. A receipt binds the tenant, delivery and receipt IDs and requires delivered status, signed DKIM and enforced MTA-STS. Use the test contract in spec/lib/chartwebprem/batch6/f26_email_edge_spec.rb for the exact fields.

The provider must preserve the reply token, original message ID and Auto-Submitted value. Both inbound paths share the same per-tenant receipt. An exact replay returns the original message ID. A changed message conflicts. Only a verified contact reply with auto_submitted equal to no appends an incoming message. Receipt, append and count commit together. Keep the receipts for the lifetime of the delivery and the provider retry window.

## Failure handling and rollback

Allow 1.5 seconds to connect and five seconds each to read and write. Timeouts, throttling, unavailable dependencies and failed receipts defer delivery with up to three jittered retries. Other client errors require operator review. Five relay failures in 30 seconds open a tenant circuit. A subsequent attempt can probe /healthz once per 15 seconds. A failed queue insertion leaves the encrypted request recoverable. Restore Redis and retry the existing delivery. Check the provider's idempotency record before any manual resend. Disable the feature and stop ingress for rollback, retain the database records and keys, and replay delayed callbacks after recovery.

## Acceptance

Use a disposable tenant with an administrator, an existing contact and one conversation. The Playwright email-edge test expects a test relay returning r25-test- plus the delivery UUID as its signed receipt ID, a dedicated test secret, and an immediately processed job. Supply TEST_USER_EMAIL, TEST_USER_PASSWORD, TEST_R25_SECRET, TEST_R25_CONTACT and TEST_R25_CONVERSATION only to the isolated runner. Confirm a single visible reply after simultaneous mailbox and webhook requests. Complete a separate staging run against the R25 sandbox to verify real signed delivery, returned headers, retries and DNS policy.
