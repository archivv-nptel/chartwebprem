# ChartWebPrem configuration service

This branch supplies a configuration API and administrator console for the 80 roadmap IDs. A write stores a versioned settings record. It does not dispatch an AI request, send a message, authorize a payment, activate a channel, or grant a user access to a conversation. Each feature owner must add its execution contract, policy, tests and rollback before enabling that behavior. See [the integration tracker](https://github.com/archivv-nptel/chartwebprem/issues/3).

## Enable and verify

1. Back up the database. Run `bundle exec rails db:migrate` on the release before switching application workers. The sixteen new migrations assume a main-branch database or an empty schema. If an earlier experimental foundation schema exists, stop and reconcile tenant IDs, idempotency rows and audit sequences before adoption. Table existence does not prove compatibility.
2. Put a dedicated high-entropy `CHARTWEBPREM_SIGNING_SECRET` of at least 32 bytes in the secret manager. Generate one per environment, for example with `openssl rand -hex 32`. Share it across workers within the environment. Never commit it. Missing or short values cause HTTP 503. Use the key rotation procedure below. A retired key verifies historical audit entries only. It cannot authorize a session.
3. Use PostgreSQL, Redis and HTTPS. Sign in as an active workspace administrator and visit `/app/accounts/42/chartwebprem/batch-1`, substituting the account ID. Batches 1–16 expose five configurations each. Session credentials use the normal dashboard authentication headers. API tokens use Chatwoot's token entitlement and MFA checks. Bots, agents and unprivileged custom roles cannot manage configurations.
4. Save a configuration, reload, change the status and confirm its version increases. Reopen the old version in a second tab to verify that stale edits fail. Confirm deletion explicitly. Removing the signing secret disables configuration operations without removing records. Roll back the application before the database. Reversing the migrations drops all configuration, audit and usage data. Restore from backup if needed.

## Upgrade and recovery

The first migration checks for pre-existing `chartwebprem_` tables before any DDL. If it stops, save an encrypted dump and rehearse the conversion on a restored database. Do not mark the migrations as applied to silence this check. Map tenant IDs to existing accounts, preserve receipt and ledger ownership, verify sequence continuity and reconcile orphan rows. Move experimental tables to a separate schema outside the search path, run the migrations and import only validated rows. Reconcile the counts, receipt digests and audit signatures before opening writes. Keep an encrypted restore point and roll the service back before restoring the old database. A schema migration alone cannot infer a historical tenant mapping.

Freeze configuration writes during rotation. For each distinct tenant and feature in `Chartwebprem::AuditChainEntry`, run `Chartwebprem::Persistence::ActiveRecordRepository#verify_audit!` with the deployment keys before and after the change. Archive the resulting signed head outside the primary database to detect truncation. The service checks the tail on each append. This is not a full historical verification. The setting and receipt roll back if that check fails.

Configure `CHARTWEBPREM_RETIRED_AUDIT_KEYS` as a secret JSON array with up to 16 distinct prior keys, newest first. Include the former active key. Rotate `CHARTWEBPREM_SIGNING_SECRET` on every web and job process in one deployment. The current key signs new entries with a version and key identifier, and bare legacy HMACs remain verifiable. Run one test write and verify the complete chain before reopening traffic. An invalid list yields HTTP 503 and an unverifiable tail yields HTTP 409. Never log the array. To roll back a key change put the new key in the historical list and restore the prior active key. Older binaries cannot verify versioned signatures. Retain the verifier until all relevant backups and signed rows have passed their approved retention period. Deleting an account still cascades its receipts, so export required evidence first.

## Review deployments

The Deploy Check job starts production Rails against isolated PostgreSQL and Redis with ephemeral keys on every PR. The image build and frontend jobs verify asset compilation separately. Set the GitHub repository variable `CHARTWEBPREM_REVIEW_APP_DOMAIN` to the hosted suffix (for example `herokuapp.com`) when a provisioner creates `chartwebprem-pr-<number>.<domain>`. Configured hosted checks are mandatory. With no domain, CI announces that only the runner deployment was verified. Require a hosted smoke test and restore rehearsal before a production release.

## Request budget

Each account starts with 120 configuration requests and recovers 20 per second. Every alias and worker shares the same Redis hash. A competing write invalidates the pending debit. The next attempt reads the new balance and charges only on a successful transaction. Exhaustion returns 429 with a retry interval. Redis errors and persistent contention after 16 attempts return 503. The real Redis concurrency specs use the application's Redis URL and isolated random keys. The balance and timestamp fields remain compatible with the previous release.

## API contract

Send the single explicit `account_id` query parameter on every request. Supply the existing Chatwoot user credential. `GET /api/v2/chartwebprem/catalog` returns the allowed canonical path and roadmap alias for each ID from `config/chartwebprem_features.json`. The alias and short path share data. The path fixes the feature ID. The API refuses extra body fields.

For example, send `POST /api/v2/chartwebprem/copilot?account_id=42` with `Content-Type: application/json` and a fresh `Idempotency-Key` of 1–128 visible ASCII characters without spaces. Use a unique configuration name and a nonempty object. The entire body is limited to 16 KiB. Configuration is stored as JSONB. Exclude credentials, customer messages and regulated data.

```json
{"entity_key":"routing.eu","payload":{"nodes":["triage","review"],"edges":[["triage","review"]]}}
```

When nodes or edges are present, send both arrays. Graphs allow 1–128 unique named nodes and up to 512 distinct directed edges. The server rejects cycles and unknown nodes. A first write returns 201. Repeating a request with the same actor, feature, tenant, name, key and equivalent JSON returns the current record with 200. After an uncertain response, retry with the same key. Reusing the key with different input, after deletion or as another actor returns 409.

- GET the collection for up to 50 records per page, newest first, with `page=1` through `9999`. GET `/:id` for an individual record.
- PATCH `/:id` with `{"expected_version":1,"status":"degraded","payload":{"region":"eu"}}`. Use `active` or `degraded`. DELETE `/:id` with only `expected_version`. Stale versions return 409. Reload before submitting another edit.
- GET `/:id/stream` for a finite server-sent event containing the latest version and status. Reconnect after five seconds with `Last-Event-ID`. This is a version snapshot. It does not replay intermediate edits or expose settings in the stream.
- Handle 400 for invalid input, 401/403 for denied access, 404 for unavailable records, 409 for conflicts, 429 for a depleted tenant bucket and 503 for unavailable configuration dependencies. Never retry an unrelated operation automatically.
- The write transaction rechecks the administrator membership and serializes updates on the account. Create and update each append one operational usage unit. Delete retains usage and the idempotency digest. These units are **not invoices**. Audit entries contain a signed digest and metadata. Account deletion cascades through all 34 tables, including receipts. Resolve regulatory retention obligations before allowing production deletion.

## Porting a feature from the original branch

The F01–F80 branches were authored against `76dc90a`. Their standalone SQLite examples exercise useful domain cases, but the Rails API intentionally requires authenticated PostgreSQL storage. Do not merge those branches unchanged. Preserve the original base for reproducing those examples. Move a feature to the application in this order.

1. Keep the two catalog paths for configuration. Give business operations a distinct route under the appropriate account resource, with the same policy on the short and roadmap forms. Add request specs for the actual controller, including the side effect. A 201 from the settings endpoint only proves persistence.
2. Replace the two versions of `dispatch_secured` and controllers that take Ruby keyword arguments with parameterless Rails actions. Resolve the user and selected account through the existing Chatwoot authentication flow. Require live membership and a policy on the target conversation, inbox or other resource. Never infer operator rights from access to settings. Refuse client-supplied actor, lock-holder and approval identities.
3. Replace `CompositionRoot.fNN_service` calls with an explicit constructor for the merged service and its policy, dependencies and secrets. Keep the authenticated principal in the request scope. The configuration repository accepts a trusted feature ID at construction. Callers cannot change the tenant or feature in a method argument.
4. Use a stable unique key per setting. The original services pass one constant `ENTITY_KEY` for many objects. Store executable workflows, leases and other business entities in their own normalized tables with account and parent constraints. Do not treat the settings ledger as billable usage. Charge and enqueue a domain operation once in its own transaction with a unique receipt and outbox. Recheck authorization in the worker before external effects.
5. Port the original service cases to `rails_helper` and the actual database. Exercise two accounts, replay after success and deletion, simultaneous writers, Redis loss, denied access, rollback and recovery. Add a dashboard journey against the server and a migration and rollback rehearsal. Run the verification gate on the resulting feature commit.

Configuration payloads accept at most 32 nested levels and reject null bytes, including in object keys. The 16 KiB request budget includes the JSON envelope.

## Local evidence

Use the locked Ruby and Node versions, PostgreSQL with pgvector, Redis and the project dependencies. Run `bundle exec rspec spec/lib/chartwebprem spec/controllers/api/v2/chartwebprem --format json --out /tmp/foundation.json`, `node --test scripts/ci/verify-pr-evidence.test.mjs`, and `node scripts/ci/verify-pr-evidence.mjs --test-report /tmp/foundation.json`. Run `pnpm test app/javascript/dashboard/routes/dashboard/chartwebprem/specs`. With an isolated seeded administrator and running application, set `BASE_URL`, `TEST_USER_EMAIL` and `TEST_USER_PASSWORD`, then run `pnpm --dir tests/playwright exec playwright test tests/e2e/ui/chartwebprem-configuration.spec.ts --project=chromium`. The test creates and deletes a uniquely named configuration and leaves its audit and usage receipts.
