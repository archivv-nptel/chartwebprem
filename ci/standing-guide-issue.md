# Standing Engineering & Verification Guide (ChartWebPrem)

All pull requests targeting `main` on `archivv-nptel/chartwebprem` must satisfy the 4-layer exact-100% production standard:

1. **Layer 1:** Idempotent PostgreSQL/Rails migrations (`IF NOT EXISTS`, composite tenant indexes, `ON DELETE CASCADE`) + live DB repositories (no volatile in-memory runtime adapters).
2. **Layer 2:** Real cryptography (`OpenSSL::HMAC` SHA-256, `Digest::SHA256`, AES-256-GCM), per-tenant isolation, optimistic locking (`409`), idempotency, immutable usage ledgers, and Kahn's DAG cycle validation.
3. **Layer 3:** Fail-closed auth through `Chartwebprem::AuthGuard` + `Chartwebprem::CompositionRoot` (real Chatwoot `AccessToken` + `AccountUser` + validated `CHARTWEBPREM_SIGNING_SECRET`, zero spoofable headers), dedicated + roadmap slug routes, `Cache-Control: no-store`.
4. **Layer 4:** Mounted interactive Vue 3 CRUD UI + positive & negative RSpec tests emitting a JSON test report validated by `scripts/ci/verify-pr-evidence.mjs` with `0` failed and `0` skipped examples.

Never write `Closes #1` / `Fixes #1` or `Closes #2` / `Fixes #2` on master trackers; always reference `Part of #<tracker> (<FEATURE_IDs>)`.
