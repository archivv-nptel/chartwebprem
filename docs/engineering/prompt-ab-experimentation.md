# R16 Prompt A/B Experimentation

Use `{"enabled":true,"treatment_percent":50}` for an active experiment. The setting ID defines a cohort. Recreating it starts a new experiment. Changing the split affects only new participants. The server derives the subject from the scoped conversation and never accepts a customer hash from the browser. No prompt or raw customer identifier is included in the assignment record. Disable the setting to stop new assignments.

Each participant gets a stable assignment ID. Use that ID to deduplicate exposure events. A replay returns the original receipt, including its original first-exposure flag. Never sum that flag across requests. These are assignment counts only. Confirm actual prompt presentation and eligible outcomes with the R16 and R07 adapters before analyzing lift.

## Running the operation

Apply the operation receipts migration once before deploying the application. Configure the foundation signing secret. In the feature's administration batch, create an active setting with the policy above. Review the account conversation number, then confirm the action. Check the returned receipt before retrying after a timeout. Configuration edits never run an action.

Authenticated administrators can POST JSON to `/api/v2/chartwebprem/prompt-ab-experimentation/{configuration_uuid}/operations?account_id={account_id}`. The alternate slug is `r16-support-script-ai-prompt-ab-experimentation`. Supply the integer conversation display number as `conversation_id`, the positive integer `expected_version` and a fresh printable `Idempotency-Key` header. The same operator can replay an identical request while the version remains active. Recheck authorization on every request. A stale policy, key conflict or duplicate effect returns 409. Malformed inputs return 400. A missing record returns 404.

Degrade the setting to stop new work. Reconcile previously completed actions and drain workers before reverting code. Keep receipts for audit and recovery. Back them up before removing the shared table, which may be used by other installed operations. Account, conversation or actor deletion cascades to receipts. These operational records are unsuitable for invoicing.
