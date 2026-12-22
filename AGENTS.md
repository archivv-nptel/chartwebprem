# AGENTS.md — ChartWebPrem Engineering & Verification Guide

All human and automated contributors working in `archivv-nptel/chartwebprem` MUST follow these non-negotiable standards:

1. **Exact 100% 4-Layer Production Standard**
   - **Layer 1 (Storage):** Normalized PostgreSQL/Rails migrations (`IF NOT EXISTS`, composite tenant-scoped indexes, `ON DELETE CASCADE`) + live ActiveRecord/SQL repository classes. Never wire volatile in-memory `Hash`/`Array` runtime adapters inside production API controllers.
   - **Layer 2 (Domain & Crypto):** Real cryptography only (`OpenSSL::HMAC` SHA-256, `OpenSSL::Cipher` AES-256-GCM, `Digest::SHA256`, constant-time verification). Never use MD5, FNV-1a, or hardcoded runtime signing secrets.
   - **Layer 3 (Auth & API):** Authenticate exclusively via `Chartwebprem::AuthGuard` + `Chartwebprem::CompositionRoot` backed by Chatwoot `AccessToken` + `AccountUser` lookups and validated `CHARTWEBPREM_SIGNING_SECRET`. Never trust raw spoofable headers (`x-tenant-id`, `x-actor-id`, `x-actor-roles`, `x-actor-permissions`). Every feature requires its own dedicated validated REST route plus its exact roadmap slug alias route with `Cache-Control: no-store`.
   - **Layer 4 (UI & Tests):** Mount interactive Vue 3 CRUD pages inside `app/javascript/dashboard/routes/dashboard/dashboard.routes.js` wired via authenticated `fetch()`. Every PR requires positive and negative RSpec regression tests emitting a JSON test report with 0 failures and 0 skipped tests.

2. **Issue Tracking Discipline**
   - Never write `Closes #1`, `Fixes #1`, `Closes #2`, or `Fixes #2` on master roadmap tracker issues. Always use `Part of #<tracker> (<FEATURE_IDs>)`.

3. **Local Verification Before Commit**
   - `rubocop --except Style/OneClassPerFile,Rails/IndexWith,Rails/IndexBy,Rails/NegateInclude` (0 offenses)
   - `rspec <specs> --format json --out <report.json>` (0 failed, 0 pending/skipped)
   - `node --test scripts/ci/verify-pr-evidence.test.mjs`
   - `node scripts/ci/verify-pr-evidence.mjs --diff <diff> --test-report <report.json>` (`PR_EVIDENCE_PASSED`)

See `docs/engineering/verification.md`, `docs/engineering/incidents.md`, and `docs/engineering/controls.md`.
