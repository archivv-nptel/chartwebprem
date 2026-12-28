# Resolution surveys (R21-F07)

Start with one account on an HMAC-verified website inbox. Leave native inbox CSAT disabled to avoid sending two surveys. The visitor can select CSAT or NPS and agree, refuse or withdraw before dispatch. Administrators see delivery status in the conversation contact panel. Refusals and withdrawals are terminal. Resolving or reopening a conversation never creates another invitation.

## Deployment

Use the foundation migration and signing key. No extra tables are required. Deploy Rails, widget, dashboard and workers together. Set the following through the secrets manager before enabling traffic.

- `CHARTWEBPREM_R22_SURVEY_URL` points to the exact HTTPS receiver. Configure `CHARTWEBPREM_R22_CERT`, `CHARTWEBPREM_R22_KEY` and `CHARTWEBPREM_R22_CA` as local PEM paths. Client and server authenticate each other.
- `CHARTWEBPREM_R22_SURVEY_USER_ID` identifies the dedicated callback user. Grant administrator membership only in participating accounts. Use normal API authentication plus a separate random `CHARTWEBPREM_R22_SURVEY_SECRET` of at least 32 bytes.
- Enable accounts in `CHARTWEBPREM_R22_SURVEY_ACCOUNTS` as comma-separated numeric IDs. Start the medium worker queue and enable the scheduled recovery job. Monitor pending age, failed attempts and invitations in sending for more than a minute.

## Contracts

GET `/api/v1/widget/survey_invitation` uses the signed visitor token and website token. POST with an Idempotency-Key and JSON containing schema_version 1, the returned numeric conversation_id, survey_type csat or nps, and boolean accepted. Withdraw using a fresh key. A conflict requires refreshing the status.

The worker sends a CloudEvents 1.0 JSON POST with a stable invitation UUID in both id and Idempotency-Key, tenantid and data containing invitation_id, conversation_id (internal ID) and survey_type. R22 must durably deduplicate that UUID before returning a successful JSON receipt with the exact invitation_id and accepted set to true. The client times out at four seconds. Seven jittered retries follow the first attempt. The circuit breaker isolates each tenant and receiver. The recovery scan reclaims abandoned sends after a minute. A transport timeout can follow a successful remote send, so the receiver must return the same receipt on replay.

POST to `/api/v2/chartwebprem/csat-nps-handoff-to-r22-surveys/invitations/:id/response?account_id=N` with the UUID as Idempotency-Key. Send schema_version 1 and an integer score (CSAT 1–5 or NPS 0–10). X-Survey-Timestamp is Unix seconds within five minutes. X-Survey-Signature is hex HMAC-SHA256 over the timestamp, account ID, UUID and exact JSON bytes joined by dots. Retry with a fresh signature after a lost acknowledgement. The first receipt returns 201, an identical replay 200 and a different answer 409. A 409 before delivery acknowledgement requires retry after delivery. GET invitations/stream returns account audit progress with Last-Event-ID. The shorter csat-nps slug has the same contract.

## Recovery and rollback

Pause account enrollment before replacing the receiver or rotating the foundation signing key. Verify that outstanding events have drained first. A changed receiver fingerprint or loss of consent cancels queued sends. A failed job can be retried from the dashboard with the original UUID after the receiver is repaired. Disabling an account prevents new sends. A request already accepted by R22 cannot be recalled. Retain receipts through rollback. Reconcile R22 acceptance by UUID before re-enabling a tenant. Load-test end-to-end scheduling, delivery delay and acknowledgement loss on the intended R22 deployment before rollout.
