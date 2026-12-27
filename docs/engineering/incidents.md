# Security & Reliability Incident Patterns (Prevented by Gate)

This register documents defect classes explicitly blocked by the `chartwebprem` CI verification gate and `Chartwebprem::AuthGuard`.

| ID | Incident Class | Root Cause Prevented | Automated Control |
|---|---|---|---|
| `INC-01` | Header Identity / Role Spoofing | Trusting client-supplied `x-tenant-id`, `x-actor-id`, `x-actor-roles`, or `x-actor-permissions` without server-side credential verification | `Chartwebprem::AuthGuard` returns `401` on spoofed-only headers and `403` on tenant/header mismatch; `verify-pr-evidence.mjs` blocks unguarded header reads in diffs |
| `INC-02` | Hardcoded Signing Secret Fallback | Runtime routes falling back to static string secrets when `CHARTWEBPREM_SIGNING_SECRET` is unset or weak (`< 32` bytes) | `Chartwebprem::CompositionRoot` fails closed on missing/weak secrets; CI diff validator rejects hardcoded secret fallbacks |
| `INC-03` | Volatile In-Memory Production Adapters | Shipping an in-memory `Hash`/`Array` store as the live API runtime adapter, causing data loss across Puma workers/restarts | Production controllers wire exclusively to PostgreSQL/ActiveRecord repositories |
| `INC-04` | Cross-Tenant Data Leakage & Global Degraded Mode | Sharing mutable degraded-mode flags or unscoped queries across tenants | Per-tenant scoped queries + per-tenant degraded-mode sets + negative cross-tenant `403` tests |
| `INC-05` | Non-Cryptographic Integrity Digests | Using MD5/FNV-1a/CRC32 for audit chains, checksums, or webhook signatures | Only `OpenSSL::HMAC` SHA-256, `Digest::SHA256`, and AES-256-GCM with constant-time verification |
| `INC-06` | Skipped Tests & Unverified PR Claims | Merging PRs with `pending`/`skip` specs or missing machine-readable JSON test reports | `scripts/ci/verify-pr-evidence.mjs` fails closed on any failed/skipped test or missing evidence |
