# Engineering Controls & CI Enforcement Matrix

| Control | Enforcement Point | Failure Mode |
|---|---|---|
| PR Evidence & Diff Policy | `scripts/ci/verify-pr-evidence.mjs` (`ChartWebPrem Policy` job) | Fails closed (`exit 1`) on forbidden patterns, missing verification evidence, or non-zero failed/skipped tests |
| Ruby Style & Static Analysis | `rubocop --except Style/OneClassPerFile,Rails/IndexWith,Rails/IndexBy,Rails/NegateInclude` | Fails closed on any offense (0 errors, 0 warnings) |
| RSpec Positive & Negative Suite | `rspec --format json --out <report.json>` | Fails closed on any failure, pending, or skipped example |
| CI Evidence Unit Tests | `node --test scripts/ci/verify-pr-evidence.test.mjs` | Fails closed on any regression in policy validator |
| Auth & Tenant Isolation Guard | `lib/chartwebprem/auth_guard.rb` + `spec/lib/chartwebprem/auth_guard_spec.rb` | Returns `401` on missing/invalid/spoofed-only auth, `403` on cross-tenant or insufficient role, `Cache-Control: no-store` |
| Main Branch Protection | `ci/main-rules.json` + `ci/protect-main.sh` | Requires `ChartWebPrem Policy` and `ChartWebPrem Verification Gate` status checks, blocks force pushes and direct pushes |
