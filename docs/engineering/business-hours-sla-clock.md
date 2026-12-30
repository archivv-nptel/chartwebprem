# Follow-the-Sun Business-Hours SLA Clock

The operation measures the union of office shifts from ticket creation to server time, capped at 366 days. Each shift has a Sunday-based weekday, opening minute and exclusive closing minute. A closing minute before the opening denotes an overnight shift. Holidays exclude the local calendar day. Pauses are UTC half-open ranges. Overlap is counted once. The result includes UTC intervals, effective seconds and the breach decision. A target is breached after it is exceeded.

```json
{"offices":[{"zone":"America/New_York","shifts":[[1,540,1020],[2,1320,120]],"holidays":["2026-12-25"]}],"pauses":[],"target_minutes":120}
```

Policy pauses affect all subscribers. Use ticket snooze and reopen for a customer-specific pause.

## Running the operation

Apply the operation receipts migration once before deploying the application. Configure the foundation signing secret. In the feature's administration batch, create an active setting with the policy above. Review the account conversation number, then confirm the action. Check the returned receipt before retrying after a timeout. Configuration edits never run an action.

Authenticated administrators can POST JSON to `/api/v2/chartwebprem/business-hours-sla-clock/{configuration_uuid}/operations?account_id={account_id}`. The alternate slug is `follow-the-sun-holiday-shift-business-hours-sla-clock`. Supply the integer conversation display number as `conversation_id`, the positive integer `expected_version` and a fresh printable `Idempotency-Key` header. The same operator can replay an identical request while the version remains active. Recheck authorization on every request. A stale policy, key conflict or duplicate effect returns 409. Malformed inputs return 400. A missing record returns 404.

Degrade the setting to stop new work. Reconcile previously completed actions and drain workers before reverting code. Keep receipts for audit and recovery. Back them up before removing the shared table, which may be used by other installed operations. Account, conversation or actor deletion cascades to receipts. These operational records are unsuitable for invoicing.

## Schedule and recovery

Migrate the operation receipts and the SLA clocks and pauses before deploying the workers. Run the scheduled_jobs queue. With the first confirmed operation the conversation subscribes to the selected policy. A single locked clock owns its next check. The scheduler revisits due rows each minute, including after Redis downtime. Duplicate jobs recheck the row inside the transaction. The next check occurs at the first working second beyond the budget, even if a holiday or overnight break follows the deadline.

An R18 calendar publisher can use the authenticated configuration PATCH on either slug with the last expected version, status and full office policy. Use a dedicated administrator credential subject to the tenant API and MFA policy. Stale writes return 409. A committed version change invalidates old deadlines in the same transaction. Recalculation uses the new calendar for the entire measured period. An invalid or disabled calendar blocks its clocks until the next valid change. A snooze or resolution opens an audited pause for that conversation only. Reopening closes the pause. An authenticated GET on either slug at `/:id/clocks/:conversation_id` with the account query returns the latest stored measurement. The conversation number is the account's display ID.

The supported measurement period starts at ticket creation and spans up to 366 days. An unreachable target within the forward horizon gets another check in one day. Monitor blocked rows, including expired measurement periods. Stop the scheduler and roll back the app before reverting the clock migration. Preserve the pause history and configuration snapshots in backup. Never revert the shared receipts migration if other operations still depend on it.
