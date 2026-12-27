# Help Center export

Configure the canonical HELPCENTER_URL or FRONTEND_URL. An administrator can preview the first page at GET `/api/v2/chartwebprem/geo-help-center/portals/{slug}/manifest?account_id={id}` using the foundation credentials. Compare the SHA-256 digest with the published body. No administrator credentials are required to read an opted-in public manifest.

Create an active F68 configuration named `portal.12` for portal ID 12 with the exact setting `{"publish":true}`. The public URL is `/hc/{slug}/llms.txt`. The manifest lists at most 100 links per page. Drafts, archived portals, draft locales and search-excluded articles are ineligible. Links use a configured origin or registered custom domain. Turning off this configuration removes the manifest. It does not unpublish existing articles. Withdraw an article itself to remove its Markdown. Reverse proxies must respect no-store. Purge historic cache entries before rollout. Deleted or previously downloaded copies outside the application need separate handling.

The export uses the local publishing database. It makes no external indexing request and reports no remote search latency.

## Withdrawal and refresh

Configure separate administrator service identities with `CHARTWEBPREM_R24_INDEX_USER_ID` and `CHARTWEBPREM_R05_INDEX_USER_ID`. Protect their tokens through the deployment secret manager. Each bound token can read only its own account and destination. Sessions are refused. The configuration change and content callbacks write a portal ID and destination to the PostgreSQL outbox in the same transaction. Article text and private titles never enter this feed.

On either feature slug, GET `/indexes/R24/changes?account_id=42` or the corresponding R05 route. Consume up to 50 events in order, deduplicating by event ID. On replace, evict prior routes for the whole portal including old domains, then re-read the current public manifest and public Markdown. On withdraw, delete all versions including embeddings, snippets and edge objects. Treat a missing manifest as a withdrawal. Only after deletion or replacement succeeds, POST to `/indexes/R24/changes/{event_id}/acknowledge?account_id=42`. Replays return the original timestamp. Leave the row pending on downstream failure. Monitor oldest pending age per destination.

Before rollout, purge historical caches and enable the setting to publish an initial replacement. Before rollback, disable publication, drain both feeds and verify the downstream purge. Bulk database changes that bypass Rails callbacks require a fresh portal reconciliation.
