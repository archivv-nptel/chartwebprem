# R38 routing and sensitive data

Use the administrator console under ChartWebPrem batch 2, R21-F10. The separate routing policies are the only settings used for completions. A policy edit needs a matching version and will disable the test form until saved. Use synthetic prompts for testing.

## Enable a tenant

Apply the foundation schema, configure the audit keyring and connect Redis. Set CHARTWEBPREM_R38_URL to the approved HTTPS chat-completions endpoint. Supply file paths for CHARTWEBPREM_R38_CERT, CHARTWEBPREM_R38_KEY and CHARTWEBPREM_R38_CA. Share a separate random CHARTWEBPREM_R38_SIGNING_KEY of at least 32 bytes with R38 via the secrets manager. R38 must validate the client certificate, HS256 capability (iss R21, aud R38, tenant sub, model, jti and 30 second expiry) and deduplicate on the trace UUID across retries.

CHARTWEBPREM_R38_CATALOG is JSON keyed by numeric account ID. An example configuration for account 42 follows. Substitute approved prices and measurements before enabling any deployment.

```json
{"42":{"max_cost_per_1k":0.25,"models":[{"id":"fast","cost_per_1k":0.1,"latency_ms":120,"quality_score":0.91}]}}
```

Only configured model IDs are eligible. A change in pricing or quality invalidates affected policies until an administrator saves them again. The price limit is per 1,000 tokens. R38 enforces actual token billing and account quotas. There is no direct model fallback. Removing the tenant from the catalog disables execution without deleting audit evidence.

## Contract and recovery

Use authenticated JSON and account_id under /api/v2/chartwebprem/r38-unified-ai-router-dlp-guardrails/policies or the ai-router alias. Send schema_version 1. POST accepts name, models (IDs), max_cost_per_1k, max_latency_ms, min_quality and dlp_mode (block or redact). PATCH the UUID with the full policy and expected_version. DELETE needs the expected_version. GET stream supports Last-Event-ID.

POST to the policy UUID followed by /completions with expected_version and prompt (at most 16 KiB). Use a fresh Idempotency-Key per create or completion. Redaction covers email, conventional SSN, Luhn-valid payment cards and the supported API-key patterns. It cannot detect arbitrary secrets. Keep request bodies out of gateway logs. The provider receives only protected text and one approved model. Only a single assistant text response is accepted. The API checks the output again and renders it as text. Prompts and replies are never saved to the routing trace, outbox or audit log.

A 400 means invalid input or blocked data. A 409 requires a fresh policy check or completion of the active attempt. On 503 continue manually or retry with the same tenant, user, key, policy version and exact input after Retry-After. The provider timeout is four seconds. The lease expires after 15 seconds. Three retries are permitted with jitter. A replay after success returns metadata only. A rejected response or exhausted retry budget returns 502. Check R38 by trace ID before initiating a new request. Reconcile charges there. Test a lost receipt and a policy revocation with the actual provider before enabling customer traffic.
