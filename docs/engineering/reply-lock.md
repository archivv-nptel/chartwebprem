# Agent reply leases

Apply the lease migration before enabling the `conversation_reply_lock` account feature. Check for duplicate experimental rows grouped by tenant and ticket before migration. Resolve duplicates only after disabling writes and archiving the affected records. Disabled accounts retain the ordinary sending path.

The public composer renews on input at most once every five seconds and checks again before sending. Direct public sends, templates, forwarded messages created through the message builder and retries enforce the same lease. Private notes and bot delivery remain independent. Each account and internal conversation ID has one 15-second lease. A lost Redis key cannot override a live PostgreSQL record. A failed Redis operation denies the claim. The caller should retain the local draft and wait for a new explicit send after recovery.

A user with conversation access can POST or DELETE `/api/v2/chartwebprem/collision-lock/conversations/17/lease?account_id=42` with an empty body and Chatwoot authentication. The roadmap alias is `multiplayer-agent-collision-lock-live-co-drafting`. These routes require the foundation signing secret. The number is the conversation display ID. HTTP 204 means held or released, 409 indicates a conflicting owner. The server selects the actor and the time. An abandoned lease expires without requiring a cleanup worker. Redis expires the key and the next successful claim replaces the database row.

Changes submitted to the shared draft API create a revision containing the actor and SHA-256 digest. No draft text is stored in the audit table. This lease coordinates different agents. It does not establish delivery by an external carrier or merge conflicting drafts. Disable the flag and drain requests before reverting the application. Rolling back the migration drops the revision history. Back it up first.


## Safe public send retries

Migrate the send receipts before enabling the flag. The dashboard already supplies a per-message echo ID. API clients can specify a stable printable ASCII Idempotency-Key of 1–128 bytes. The header takes precedence over the echo ID. Keep the key and body unchanged after a timeout. An authenticated retry by the same user in the same conversation returns the original message without repeating the delivery job. Reusing a key with a different payload returns 409. Invalid keys return 400. The transaction stores the message ID, actor, scoped key and a digest including attachment content. Unkeyed legacy sends still require a lease but cannot be deduplicated. Private notes bypass public-send receipts.

Use the message ID to reconcile channel status and source ID. A created message is not evidence of downstream acceptance. Disable writes and retain receipts until outstanding retries have drained before rolling back the migration.
