# Inbox processing and private review

Part of #1 (R21-F02). Batch 1 shows the newest 50 public inbound text messages on the account from native web, WhatsApp and email inboxes. Review opens the original conversation. The separate handoff action writes one private note with the canonical message ID after verifying the current checksum. No public send occurs. Submitted processing records have a separate lifecycle and never mutate the original inbound message.

## HTTP

Use either `/api/v2/chartwebprem/omnichannel/messages` or `/api/v2/chartwebprem/omnichannel-unified-inbox-web-wa-email/messages` with the authenticated administrator session and an account ID query parameter. Use integer `schema_version` 1 for JSON writes. Creation requires a stable Idempotency-Key, channel, UTF-8 body and lowercase hex `expected_sha256`. The body limit is 128 KiB. Use `expected_version` for PATCH or DELETE. Use POST `handoff` with the incoming message ID and checksum for a private review. A changed source conflicts. Resume the bounded GET `stream` using Last-Event-ID.

## Transport

Run `bundle exec rake chartwebprem:inbox` in a separate Rails process with the foundation signing secret and Redis. Mount the client CA, server chain and server private key at the paths in `CHARTWEBPREM_INBOX_CA`, `CHARTWEBPREM_INBOX_CERT` and `CHARTWEBPREM_INBOX_KEY`. Bind a private interface using `CHARTWEBPREM_INBOX_BIND` or use the loopback default. Never expose the service without mutual TLS. Deploy the API and worker together after the foundation migrations.

After administrator authentication, POST `ticket` with the schema version and send the short-lived response ticket as Bearer authorization metadata. Never log it. The bidirectional RPC `/chartwebprem.v1.Omnichannel/Ingest` takes and returns streams of `google.protobuf.BytesValue`. Each request contains a UTF-8 JSON object with the same creation fields and an additional `idempotency_key`. Each acknowledgement contains a CloudEvent with the state ID and checksum. Membership is rechecked on each frame.

If a stream fails, renew the ticket when necessary. Retry only unconfirmed frames with the original keys and content through gRPC or HTTP. Back off on capacity errors. Both transports share one PostgreSQL idempotency ledger. Stop the listener and drain publishers before rollback. Preserve the ledger and audit keys.
