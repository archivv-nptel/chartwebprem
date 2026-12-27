# Asynchronous Captain tasks

[Tracker #1, R21-F01](https://github.com/archivv-nptel/chartwebprem/issues/1) covers the co-pilot sidecar. This first implementation lets an authenticated agent request a conversation summary, a draft reply, or both. It never sends a reply to a customer.

## Submit a run

Set the foundation signing secret. The short execution alias is `/api/v2/chartwebprem/copilot/runs`. The parent path remains the configuration API. Use the account's normal Chatwoot user credentials. The account must have Captain tasks enabled, and the user must be able to view the conversation. API tokens remain subject to the existing API and MFA checks. Use a client that can send authentication headers on every request, including stream reconnects.

Send `POST /api/v2/chartwebprem/ts-ai-agent-co-pilot-sidecar/runs?account_id=42` with `Content-Type: application/json` and a new `Idempotency-Key` header of 1–128 printable ASCII characters without whitespace. Use the conversation's **display ID** within that account.

```json
{
  "version": "internal.core.v1",
  "conversation_id": 17,
  "tasks": {
    "summarize": [],
    "reply_suggestion": ["summarize"]
  }
}
```

Each task name can appear once. Its array lists prerequisites in this request. Independent tasks run in a stable order, with the summary first. Dependencies control order only. Each task uses the current conversation through its existing Captain service, including the configured model, permissions and usage limits. Each successful task can consume a separate response credit.

The API returns `202` for queued or running work and `200` for a terminal result. Repeating the same key and request returns the stored run. Reusing a key for another agent, conversation or plan in the same account returns `409`. The same key in another account is independent. Invalid keys, versions, task graphs or input types return `422`.

## Read results

- GET the returned `Location` for the current JSON snapshot. It includes the run ID, status, conversation display ID, version, checkpoints, latest SHA-256 audit checksum and `events_url`.
- GET `events_url` for server-sent events named `com.meridian.r21.ts_ai_agent_co_pilot_sidecar.v1`. Each response sends the available checkpoints and closes. Reconnect after the advertised delay with the last received `Last-Event-ID`. Stop on a terminal event or HTTP `204`. This keeps idle connections from occupying Rails workers.
- Read each successful step's `task` and `message`. A checkpoint ID is local to its run. A checksum mismatch returns `409` without exposing the stored content.

Only the requesting agent can retrieve the run. The API rechecks conversation access on reads and the worker checks access before each task. Chatwoot stores generated text in PostgreSQL. The run excludes provider prompts, usage data and raw provider errors.

| Status | Client behavior |
| --- | --- |
| `queued` or `running` | Wait for the next checkpoint. |
| `completed` | Show the results for the agent to review. |
| `degraded` | Keep any completed steps and open the conversation for manual review. |
| `failed` | Resolve the permission or quota issue before submitting new work. |

The last checkpoint on failure includes `code`, `retryable`, `degraded_fallback_used` and `correlation_id`. A retry with the **same** key only retrieves the existing run. To deliberately retry unfinished work, submit only the required tasks with a new key. A database pool timeout can return `503` before the result is known. Retry that request with the original key.

## Deployment and recovery

Run the migration before enabling the new Rails endpoints and Sidekiq workers. Use the existing Captain configuration and the `default` and `scheduled_jobs` queues. The standalone API uses the existing Chatwoot services. External gateway transport, mutual TLS between services and production capacity testing remain separate work.

The five-minute scheduler marks runs with no progress for 15 minutes as degraded. It does not repeat an uncertain provider charge. Cleanup deletes runs and their keys after 24 hours. Removing the conversation or account membership also deletes its runs. Clients should use fresh keys for new work even after the retention window.

To roll back, stop new submissions, drain in-flight jobs and revert the application and workers together. Leave the table in place until retained results can be discarded. Rolling the migration back drops all run data.

Agents can open `/app/accounts/:accountId/chartwebprem/copilot` to generate and review both results. An uncertain submission can be checked again with the same key. The page stops polling after two minutes and offers manual refresh. Changing accounts discards visible results.

Before committing each provider result, the worker reloads the operator, conversation permissions and feature flag. An in-flight revocation stops the run without saving that output. A malformed response, a message that PostgreSQL cannot store, or a provider error triggers the review-conversation action. A quota refusal remains a distinct terminal result. Never retry a charge on the basis of response text alone.
