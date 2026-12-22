# Engineering Verification Standard

Every change merged into `main` on `archivv-nptel/chartwebprem` MUST meet 100% production-readiness across all four architectural layers and pass automated CI verification with zero skipped tests and zero warnings.

## Mandatory 4-Layer Completion Criteria

1. **Layer 1 — Persistent Storage & Migrations**
   - Normalized PostgreSQL/Rails migrations with `IF NOT EXISTS` DDL, composite tenant-scoped unique/query indexes, and `ON DELETE CASCADE` referential integrity.
   - Live ActiveRecord / PostgreSQL repository classes wired into production routes.
   - **Forbidden:** Volatile in-memory `Hash`/`Array` runtime adapters inside production API controllers or composition roots.

2. **Layer 2 — Cryptographic & Domain Correctness**
   - Cryptographic primitives ONLY from Ruby standard library `OpenSSL::HMAC` (SHA-256), `OpenSSL::Cipher` (`aes-256-gcm`), `Digest::SHA256`, and constant-time comparison (`OpenSSL.fixed_length_secure_compare` / `ActiveSupport::SecurityUtils.secure_compare`).
   - **Forbidden:** Non-cryptographic hashes (FNV-1a, MD5, CRC32, toy hashes) and hardcoded signing secrets in runtime routes.
   - Per-tenant isolation, per-tenant degraded-mode sets, sliding-window circuit breakers (5 failures / 30s), adaptive token-bucket rate limiters (`429`), `Idempotency-Key` deduplication, optimistic locking (`expected_version` -> `409 Conflict`), immutable usage ledgers (`DELETE` never refunds budgets), cascading deletes without resurrection, Kahn's topological DAG cycle validation (`400`), CloudEvents 1.0 envelopes, and SSE progress streams where specified.

3. **Layer 3 — Fail-Closed Server-Side Auth & Dedicated Routes**
   - All production endpoints MUST authenticate via `Chartwebprem::AuthGuard` + `Chartwebprem::CompositionRoot` backed by Chatwoot `AccessToken` lookup, `AccountUser` membership/role lookup, and validated `CHARTWEBPREM_SIGNING_SECRET` environment configuration.
   - **Forbidden:** Trusting raw spoofable identity/role headers (`x-tenant-id`, `x-actor-id`, `x-actor-roles`, `x-actor-permissions`).
   - Every feature gets its own dedicated validated REST route PLUS its exact roadmap slug alias route, returning strict fail-closed HTTP codes (`400`, `401`, `403`, `404`, `409`, `422`, `429`, `200`, `201`) and `Cache-Control: no-store` on all responses.

4. **Layer 4 — Mounted Interactive UI & Regression Evidence**
   - Every 5-feature batch mounts an accessible interactive Vue 3 CRUD page inside `app/javascript/dashboard/routes/dashboard/dashboard.routes.js` wired via authenticated `fetch()` (loading, empty, error, active/degraded, and success states).
   - Positive and negative RSpec regression suites emit a JSON test report validated by `scripts/ci/verify-pr-evidence.mjs --test-report <path>` with `0` failures and `0` skipped examples.
