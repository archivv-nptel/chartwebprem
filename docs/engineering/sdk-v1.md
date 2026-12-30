# ChartWebPrem account SDK v1.0.0

Run the foundation migrations and `bundle exec rails db:migrate` including 20261229083822. Configure the audit key and Redis as for the configuration console. Run `python3 sdk/v1/generate.py --check` with Python 3.10+ and Go 1.24 on PATH. The ordered declarations in generate.py produce OpenAPI 3.0.3, proto3 and the typed HTTP clients. Never renumber fields or change the checked v1 digest in place. Publish a new directory and version for breaking changes. Run the contract and controller specs before publishing the versioned sdk/v1 directory.

## Issue and retire credentials

In Batch 4 choose R21-F16. Issue a short-lived grant with the least permissions necessary. Save the token immediately in a secret manager. It disappears from the panel after one minute. The API never returns it again. Revoke a grant if the response is lost. Rotation invalidates the prior token and returns one replacement for the same scopes. A failed rotation rolls back deletion. A removed administrator, suspended account, disabled grant, lost permission or expired token fails on the next request. Grant metadata and per-file SHA-256 manifests remain separate from the indexed credential digest. Database foreign keys delete the credential with its owning state.

Administrative operations require an account administrator and account_id in the query. Use either sdk-grants/grants or frozen-v1-0-openapi-grpc-typed-client-sdks/grants under /api/v2/chartwebprem. POST requires Idempotency-Key, schema_version 1, name, scopes, optional ttl_seconds (60 to 7776000) and optional sdk_targets. GET lists the latest 100 grants. Use GET by UUID for older grants. PATCH by UUID accepts only narrower scopes. DELETE revokes. POST to /:id/rotate accepts an idempotency key and ttl_seconds. All three require expected_version and schema_version. Stream audit entries with GET /stream and Last-Event-ID. No credentials are embedded in the event stream.

## Call the gateway

Download the contract at GET /api/v2/chartwebprem/sdk/v1/openapi.json. Use HTTPS, a bare origin with no trailing slash, and an Authorization Bearer header. Never send the secret as a query parameter. TypeScript and Python expose functions accepting the origin, key and typed input. Ruby uses ChartWebPremClient.new(origin, key). Go uses Client with Origin and Key plus a context argument. Keep client and transport files together. Use Go modules in the consuming project and Python package imports from sdk.v1.client. The Ruby client also reads openapi.json. HTTP clients reject redirects and use five-second operation timeouts.

| Operation | Scope | Request |
| --- | --- | --- |
| list_campaigns | read:analytics | account_id, after_id, limit |
| list_conversations | read:conversations | account_id, after_id, limit |
| change_status | write:conversations | account_id, id, expected_status, status, request_key |
| inspect_grant or HTTP verify | admin:sdk | account_id |

POST JSON to the operation under /api/v2/chartwebprem/sdk/v1. Start at after_id zero and use next_after_id until zero. Limit is 1–100. IDs are local display IDs. Changes use open, pending or resolved. Supply a unique request_key per intended change. Retry transient failures with the same key and body. A stale state or conflicting key returns 409. Re-read on conflict. A denied grant returns 401 or 403. Honor Retry-After on 429. During degraded mode access and issuance stop, and administrators can still revoke. A lost Redis connection stops the gateway. Recover the store before retrying. No background delivery is required for these transactions.

## Mutual TLS

Generate stubs from sdk/v1/account.proto with the language's gRPC plugin. For Python use `python -m grpc_tools.protoc -I sdk/v1 --python_out=. --grpc_python_out=. sdk/v1/account.proto`. Deploy `bundle exec rake chartwebprem:sdk` behind the private firewall. CWP_SDK_CLIENT_CA, CWP_SDK_SERVER_KEY and CWP_SDK_SERVER_CERT are required PEM file paths. The default CWP_SDK_BIND is 127.0.0.1:50051. Keep CWP_SDK_THREADS (default 3) within the Rails database pool. Use server hostname verification, present a client certificate and send lowercase authorization metadata with the same Bearer token. Set a five-second RPC deadline. Request size is capped at 4096 bytes. Only the shared gateway reads the tenant and grant. RPC failures map to invalid argument, unauthenticated, permission denied, not found, aborted, resource exhausted or unavailable.

## Verification and rollback

Run `bundle exec rspec spec/lib/chartwebprem/batch4/f16_sdk_grants_spec.rb spec/controllers/api/v2/chartwebprem/sdk_grants_controller_spec.rb`, `GO111MODULE=off go test ./sdk/v1`, and the sdk-grants.spec.ts Playwright scenario on a disposable administrative account. Verify generated clients with a TypeScript strict build, Python import and RBS signature parser. Confirm the local gateway auth and validation cost remains under 15 ms on representative hardware. Test a revoked credential on a second page over both transports.

To roll back, stop the RPC listener, disable both HTTP prefixes at ingress and revoke outstanding grants. Deploy the previous application before reversing the migration. Reversing it removes credential digests permanently. Issue new credentials after a subsequent rollout.
