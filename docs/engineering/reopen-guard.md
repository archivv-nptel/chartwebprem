# Post-Resolution Follow-Up & Reopen Guard

Use `{"window_hours":72}` on a resolved conversation with a recorded resolution event. The default queue schedules one check per resolution. At the deadline it rechecks the version, resolution identity, contact block and the explicit Boolean contact preference `allow_resolution_follow_up`. Missing consent suppresses the action. Reopened cases are excluded. A valid check atomically creates one follow-up request in the outbox. The event carries internal identifiers only.

The delivery consumer must revalidate consent, channel eligibility, resolution identity and suppression immediately before contact. Deduplicate by receipt ID. No message is delivered by this check alone, and billing eligibility stays false. Wire the approved template and the R38 outcome and R07 reconciliation flows before enabling outbound delivery. After a queue interruption, re-enqueue overdue scheduled receipt IDs with their account IDs.

## Running the operation

Apply the operation receipts migration once before deploying the application. Configure the foundation signing secret. In the feature's administration batch, create an active setting with the policy above. Review the account conversation number, then confirm the action. Check the returned receipt before retrying after a timeout. Configuration edits never run an action.

Authenticated administrators can POST JSON to `/api/v2/chartwebprem/reopen-guard/{configuration_uuid}/operations?account_id={account_id}`. The alternate slug is `autonomous-post-resolution-follow-up-reopen-guard`. Supply the integer conversation display number as `conversation_id`, the positive integer `expected_version` and a fresh printable `Idempotency-Key` header. The same operator can replay an identical request while the version remains active. Recheck authorization on every request. A stale policy, key conflict or duplicate effect returns 409. Malformed inputs return 400. A missing record returns 404.

Degrade the setting to stop new work. Reconcile previously completed actions and drain workers before reverting code. Keep receipts for audit and recovery. Back them up before removing the shared table, which may be used by other installed operations. Account, conversation or actor deletion cascades to receipts. These operational records are unsuitable for invoicing.

## Optional web widget delivery

For an internal widget, save a 72-hour policy with a reviewed, nonempty plain-text `widget_text` property of at most 500 bytes. This explicit opt-in binds the approved text to the version used at scheduling. Without that property the action retains the outbox transport. Do not configure a second consumer for widget events.

The default queue checks consent at scheduling maturity and again in the publication transaction. A blocked contact, an explicit ticket opt-out, a changed resolution or setting, or a revoked administrator cancels publication. Requests expire one hour after maturity. The scheduler recovers unprocessed receipts once per minute. A widget follow-up creates one public template message with the receipt identifier and never triggers a second email. The message, receipt and outbox state commit together. Published means the message is in the widget conversation. Customer reads and billable resolutions remain independent events. No check or publication authorizes billing.

Before rollback, stop recovery and drain pending widget deliveries. Degrade the policy to cancel queued work. Retain the operation receipts and pending outbox rows for reconciliation.
