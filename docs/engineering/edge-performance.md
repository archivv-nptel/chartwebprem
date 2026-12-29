# Public article caching and latency measurements (R21-F21)

The help center resolves the host, portal and published article on every request. Only the Markdown renderer's HTML is shared. A fresh page is assembled for each visitor and served with private, no-store headers. The dashboard, authentication, layout, theme, private streams, locale navigation and previews remain outside the cache. F38 and F39 clients need no additional credential.

## Cache behavior

- Anonymous HTML GET requests without query parameters, credentials, cookies or stream headers may reuse the public fragment. Check `X-Article-Cache` for bypass, miss, coalesced, memory or redis. A signed preview link always bypasses the cache.
- The key binds the renderer version, account, portal, public role, locale, article ID, revision timestamp, publication state and content. Increment the renderer version when changing HTML rendering semantics.
- The process-local LRU has a 16 MiB budget. Fragments over 64 KiB expire locally after 15 seconds, others after 60 seconds. Inputs or outputs over 256 KiB bypass storage. A bounded set of locks coalesces simultaneous fills in each process. Different processes can compute the same miss independently.
- Redis stores a five-minute signed JSON value bound to the exact key. Use the same Rails secret key base across instances. Invalid signatures, Redis timeouts and unavailable Redis fall back to rendering. Update and destruction callbacks purge the old version after commit. Other processes immediately use the new version key, and any abandoned values expire.
- Set `CHARTWEBPREM_ARTICLE_CACHE=false` in every web process to disable lookups and new measurements. Restart the processes. No database migration or blanket Redis flush is needed. Re-enable after checking that each host resolves its own portal and that published content matches an uncached render.

## Measuring the effect

As an account administrator, open Batch 5 → R21-F21, select a published article and choose **Measure rendering**. The picker offers up to 50 recent articles of at most 16 KiB in active portals. The benchmark warms the actual renderer cache, then alternates 20 fresh renders and 20 cache reads. It checks the bytes for equality and uses a monotonic clock and nearest-rank p95. The 19th sorted value in each set is reported in microseconds. A reduction of at least 40% meets the target. Short articles can miss it. Results measure server rendering only. Assess full request latency separately using representative clients and traffic.

Use either `/api/v2/chartwebprem/edge-perf/benchmarks` or `/api/v2/chartwebprem/edge-caching-streaming-latency-optimization/benchmarks`. Include `?account_id=<id>` and an authenticated administrator session. GET returns eligible revisions and the latest 20 tenant results. POST accepts only `schema_version` 1, the numeric `article_id` and the exact `version` returned by GET. The stable `Idempotency-Key` header distinguishes requests. Client measurements are rejected.

The article lock serializes conflicting runs. The shared PostgreSQL repository atomically commits the request receipt, result, usage and signed audit entry. Retry an interrupted request with the same key and revision. Expect 201 first and 200 on replay. A conflicting revision or changed body requires refreshing the article list. Degradation or an exhausted measurement budget stops new measurements. No worker is required to make results durable. The authenticated `/stream` endpoint accepts a numeric `Last-Event-ID` and returns a finite batch of CloudEvents. Reconnect with the last sequence to resume.

## Regression drill

Use two domains backed by different accounts. Warm a published article and check the second host cannot serve it at the same path. Change content, unpublish, then check the public URL and an authorized preview. Repeat with Redis unavailable and confirm anonymous articles still render. Test the dashboard in an isolated account with a published article and no previous measurements using `edge-performance.spec.ts`. It submits the same request twice concurrently and checks that only one record remains after a reload.
