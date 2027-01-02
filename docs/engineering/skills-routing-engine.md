# Skills, Language & Capacity Routing

This action assigns the oldest open unassigned conversation in its queue. Use the static policy below only for an inbox serving a single language and skill set. Do not enable competing automatic assignment writers. A successful request changes the live assignee.

```json
{"language":"ar","skills":["billing"],"agents":[{"user_id":52,"capacity":6,"languages":["ar","en"],"skills":["billing","payments"]}]}
```

Profiles declare eligibility and maximum open work. Rails checks current inbox membership, account role and availability, Redis presence and the actual open conversation count. Agents are ranked by occupied capacity, then oldest last conversation activity and user ID. A 409 can also mean a ticket is ahead, already assigned or no agent is eligible. Retry after capacity is released.

## Mixed-language inboxes

Keep the agents array and replace both language and skills on the policy with `"source":"R38/R18"`. Provision independent random secrets of at least 32 bytes in `CHARTWEBPREM_R38_ROUTING_KEY` and `CHARTWEBPREM_R18_ROUTING_KEY`. Share each only with its respective publisher. Refresh observations through authenticated administrator POST and versioned PATCH on the same feature configuration endpoint. Use these entity keys and data fields.

- R38 writes `class.<conversation database id>` with language and skills. Its lifetime is at most one hour.
- R18 writes `shifts.<inbox database id>` with a shifts array of up to 100 records containing integer user_id, start and finish. Its lifetime is at most one day.

Include observed_at and expires_at on each data object. Use whole-second UTC timestamps such as `2026-12-28T12:00:00Z`. Starts are inclusive, ends exclusive. The payload has exactly data and signature. Compute the lowercase HMAC-SHA256 hex digest of compact UTF-8 JSON `[issuer,account_id,entity_key,data]` using the issuer's key. Use strings R38 or R18, an integer account ID and recursively sorted object keys. Preserve array order. Republish after key rotation. Missing, expired or altered observations prevent assignment of that ticket.

Older verified tickets have priority within their language. A different language or invalid observation cannot hold up the queue. Inspect the receipt for the language, skills, wait time, input mode, agent, open count and capacity used at assignment. Track subsequent reassignments against pre-rollout volumes per inbox.

## Running the operation

Apply the operation receipts migration once before deploying the application. Configure the foundation signing secret. In the feature's administration batch, create an active setting with the policy above. Review the account conversation number, then confirm the action. Check the returned receipt before retrying after a timeout. Configuration edits never run an action.

Authenticated administrators can POST JSON to `/api/v2/chartwebprem/skills-routing-engine/{configuration_uuid}/operations?account_id={account_id}`. The alternate slug is `skills-language-capacity-weighted-routing-engine`. Supply the integer conversation display number as `conversation_id`, the positive integer `expected_version` and a fresh printable `Idempotency-Key` header. The same operator can replay an identical request while the version remains active. Recheck authorization on every request. A stale policy, key conflict or duplicate effect returns 409. Malformed inputs return 400. A missing record returns 404.

Degrade the setting to stop new work. Reconcile previously completed actions and drain workers before reverting code. Keep receipts for audit and recovery. Back them up before removing the shared table, which may be used by other installed operations. Account, conversation or actor deletion cascades to receipts. These operational records are unsuitable for invoicing.
