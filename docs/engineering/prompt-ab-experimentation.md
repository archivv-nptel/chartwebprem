# R16 Prompt A/B Experimentation

Use `{"enabled":true,"treatment_percent":50}` for an active experiment. The setting ID defines a cohort. Recreating it starts a new experiment. Changing the split affects only new participants. The server derives the subject from the scoped conversation and never accepts a customer hash from the browser. No prompt or raw customer identifier is included in the assignment record. Disable the setting to stop new assignments.

Each participant gets a stable assignment ID. Use that ID to deduplicate exposure events. A replay returns the original receipt, including its original first-exposure flag. Never sum that flag across requests. These are assignment counts only. Confirm actual prompt presentation and eligible outcomes with the R16 and R07 adapters before analyzing lift.

## Running the operation

Apply the operation receipts migration once before deploying the application. Configure the foundation signing secret. In the feature's administration batch, create an active setting with the policy above. Review the account conversation number, then confirm the action. Check the returned receipt before retrying after a timeout. Configuration edits never run an action.

Authenticated administrators can POST JSON to `/api/v2/chartwebprem/prompt-ab-experimentation/{configuration_uuid}/operations?account_id={account_id}`. The alternate slug is `r16-support-script-ai-prompt-ab-experimentation`. Supply the integer conversation display number as `conversation_id`, the positive integer `expected_version` and a fresh printable `Idempotency-Key` header. The same operator can replay an identical request while the version remains active. Recheck authorization on every request. A stale policy, key conflict or duplicate effect returns 409. Malformed inputs return 400. A missing record returns 404.

Degrade the setting to stop new work. Reconcile previously completed actions and drain workers before reverting code. Keep receipts for audit and recovery. Back them up before removing the shared table, which may be used by other installed operations. Account, conversation or actor deletion cascades to receipts. These operational records are unsuitable for invoicing.

## Presentation and outcome receipts

Apply the operation receipts migration and then the prompt observation migration. Use separate administrator service accounts for R16 and R07. Bind their user IDs with `CHARTWEBPREM_R16_PROMPT_USER_ID` and `CHARTWEBPREM_R07_PROMPT_USER_ID`. Keep tokens in secret storage. R38 must use the exact assigned arm. Request the actual arm and receipt together before showing any prompt.

On either slug POST JSON to `/:id/operations/:receipt_id/observe?account_id={account_id}` with a bearer token. Use exactly the fields `event`, `arm` and `expected_version`. R16 reports `presented` only after rendering a control or treatment prompt on an open ticket without a first reply. R07 reports `assisted` or `deflected` after a later resolution. The ticket must still belong to the same contact. An operator response disqualifies deflection. A blocked contact or stale configuration suppresses observation.

The first successful observation returns 201 and an exact replay returns 200. A second ticket cannot double-count the assignment. An inconsistent result returns 409. Event `com.meridian.r21.prompt_observation.v1` contains no prompt or raw customer ID. Deduplicate by assignment ID and event kind. Use only presented subjects with an eligible outcome to estimate lift. Preserve outbox events and observation rows until reconciliation completes. Stop publishers before reverting the migration.
