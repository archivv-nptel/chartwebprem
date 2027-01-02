# Revenue-Tier & Renewal-Aware SLA

Bind a local company ID to its external R26 account with a policy such as `{"companies":{"12":"crm-17"}}`. Only the authorized CRM synchronizer should populate the existing revenue policy cache. A snapshot must be at most five minutes old. A tied latest timestamp, future row or missing mapping prevents a decision. The operation reads no customer-provided tier or ARR field. Its receipt records the source timestamp, response deadline and decision.

Free, Pro and Enterprise targets are 240, 60 and 15 minutes. At 60 days or less to renewal the target halves, rounded down with a five-minute floor. Deadlines use UTC elapsed time. This operation does not alter the upstream cache or activate an Enterprise SLA. Configure the R26 publisher below. The F52 business-hours clock remains a separate integration.

## Running the operation

Apply the operation receipts migration once before deploying the application. Configure the foundation signing secret. In the feature's administration batch, create an active setting with the policy above. Review the account conversation number, then confirm the action. Check the returned receipt before retrying after a timeout. Configuration edits never run an action.

Authenticated administrators can POST JSON to `/api/v2/chartwebprem/revenue-sla-engine/{configuration_uuid}/operations?account_id={account_id}`. The alternate slug is `r26-revenue-tier-renewal-aware-sla-engine`. Supply the integer conversation display number as `conversation_id`, the positive integer `expected_version` and a fresh printable `Idempotency-Key` header. The same operator can replay an identical request while the version remains active. Recheck authorization on every request. A stale policy, key conflict or duplicate effect returns 409. Malformed inputs return 400. A missing record returns 404.

Degrade the setting to stop new work. Reconcile previously completed actions and drain workers before reverting code. Keep receipts for audit and recovery. Back them up before removing the shared table, which may be used by other installed operations. Account, conversation or actor deletion cascades to receipts. These operational records are unsuitable for invoicing.

## R26 snapshot intake and deadline changes

Use a dedicated service user with administrator access limited to the intended accounts. Set CHARTWEBPREM_R26_PUBLISHER_ID to that user's numeric ID in the application environment. With no binding, or with an interactive login, snapshot publication is forbidden. Existing API token entitlements, account membership and MFA checks remain in force. Do not grant this role to customers.

POST to either configuration alias with the suffix `/:id/snapshots?account_id=...`. Send an authenticated JSON body whose company and CRM identifier match the saved policy. Use the exact source observation time in UTC with six fractional digits. The example illustrates the format. A real observation must be no older than five minutes.

```json
{"company_id":12,"account_external_id":"crm-17","expected_version":1,"arr_tier":"enterprise","days_to_renewal":28,"observed_at":"2026-12-28T02:15:00.000000Z"}
```

A duplicate observation reuses the same ID. An older or contradictory observation conflicts. The cache key includes account, row and observation timestamp. A read checks the authoritative head first. A five-minute Redis lifetime can only decrease. New snapshots schedule a job on scheduled_jobs. The worker locks the active account, member, policy and open unreplied conversations, then revises the previous deadline once. Each decision writes a transactional `com.meridian.r21.revenue_deadline.v1` event for R03. Upsert by account and conversation and ignore stale source timestamps. Do not charge for a timer revision.

Disable publishing, drain refresh jobs and retain the outbox and snapshots before rolling back. Measure VIP attainment from actual first replies. Unit tests cannot establish the production hit rate.
