# Contributing to ChartWebPrem

## Pull Request Requirements

1. Branch off `main` (or the active foundation/batch branch) using descriptive names (`chore/...` or `prod/batch-<N>-<range>`).
2. Reference master roadmap issues using `Part of #1 (...)` or `Part of #2 (...)` — never `Closes` or `Fixes` on tracker issues.
3. Satisfy all 4 production layers documented in `docs/engineering/verification.md`:
   - Layer 1: PostgreSQL/Rails migrations + live DB repositories (no volatile in-memory runtime adapters).
   - Layer 2: Real cryptography (`OpenSSL::HMAC`, `Digest::SHA256`, AES-256-GCM), per-tenant isolation, idempotency, optimistic locking (`409`), and audit integrity.
   - Layer 3: Fail-closed authentication through `Chartwebprem::AuthGuard` + `Chartwebprem::CompositionRoot` + dedicated & roadmap-slug routes.
   - Layer 4: Mounted interactive Vue 3 CRUD UI + positive & negative RSpec tests with 0 failures and 0 skipped examples.
4. Run all local verification gates before opening a PR:
   - `rubocop --except Style/OneClassPerFile,Rails/IndexWith,Rails/IndexBy,Rails/NegateInclude`
   - `node --test scripts/ci/verify-pr-evidence.test.mjs`
   - `rspec --format json --out test-report.json`
   - `node scripts/ci/verify-pr-evidence.mjs --test-report test-report.json`
