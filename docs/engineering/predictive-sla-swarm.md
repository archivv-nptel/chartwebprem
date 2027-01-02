# Predictive SLA Breach & Auto-Swarm

Use `{"target_minutes":30,"manager_id":72,"backlog_threshold":5}` where the manager is a current account administrator. Run the default Sidekiq queue. A check runs at the start of the final 15 minutes before the calculated first-response deadline, or immediately if already inside the window. The job counts open conversations without first replies in that inbox. It suppresses stale settings, answered tickets, resolved tickets and revoked administrators. The manager's existing private Action Cable stream receives `chartwebprem.sla_risk`. Consumers must deduplicate by receipt ID and recheck conversation access.

This workload threshold is a deterministic signal. Integrate the authoritative adjusted calendar, manager notification rail and R38 triage before measuring avoided breaches. A broadcast does not guarantee delivery to an offline manager. Reconcile overdue scheduled receipts after a queue outage by re-enqueuing the job with account ID and receipt ID.

## Running the operation

Apply the operation receipts migration once before deploying the application. Configure the foundation signing secret. In the feature's administration batch, create an active setting with the policy above. Review the account conversation number, then confirm the action. Check the returned receipt before retrying after a timeout. Configuration edits never run an action.

Authenticated administrators can POST JSON to `/api/v2/chartwebprem/predictive-sla-swarm/{configuration_uuid}/operations?account_id={account_id}`. The alternate slug is `predictive-sla-breach-auto-swarm-escalation`. Supply the integer conversation display number as `conversation_id`, the positive integer `expected_version` and a fresh printable `Idempotency-Key` header. The same operator can replay an identical request while the version remains active. Recheck authorization on every request. A stale policy, key conflict or duplicate effect returns 409. Malformed inputs return 400. A missing record returns 404.

Degrade the setting to stop new work. Reconcile previously completed actions and drain workers before reverting code. Keep receipts for audit and recovery. Back them up before removing the shared table, which may be used by other installed operations. Account, conversation or actor deletion cascades to receipts. These operational records are unsuitable for invoicing.

## Alert recovery and acknowledgement

Run the scheduled_jobs and default queues. The scheduler revisits due, unprocessed receipts every minute and rechecks a low backlog until the final minute. The durable alert is committed before sending a manager-only invalidation. The socket carries no ticket contents. Reconnection and page reload read up to 50 unacknowledged, unexpired alerts in deadline order. Each acknowledgement reveals the next available row.

Both feature slugs accept GET on `/:id/alerts` and POST on `/:id/alerts/:receipt_id/acknowledge` with the usual account query and credentials. The manager must retain administrator access and match the active policy version. A repeated acknowledgement returns the original timestamp. Closed, replied, expired and superseded alerts cannot be acknowledged. Keep the original receipts on rollback. Disable the policy and drain the scheduler before reverting.
