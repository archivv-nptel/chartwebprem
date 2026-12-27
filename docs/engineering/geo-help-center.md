# Help Center export

Configure the canonical HELPCENTER_URL or FRONTEND_URL. An administrator can preview the first page at GET `/api/v2/chartwebprem/geo-help-center/portals/{slug}/manifest?account_id={id}` using the foundation credentials. Compare the SHA-256 digest with the published body. No administrator credentials are required to read an opted-in public manifest.

Create an active F68 configuration named `portal.12` for portal ID 12 with the exact setting `{"publish":true}`. The public URL is `/hc/{slug}/llms.txt`. The manifest lists at most 100 links per page. Drafts, archived portals, draft locales and search-excluded articles are ineligible. Links use a configured origin or registered custom domain. Turning off this configuration removes the manifest. It does not unpublish existing articles. Withdraw an article itself to remove its Markdown. Reverse proxies must respect no-store. Purge historic cache entries before rollout. Deleted or previously downloaded copies outside the application need separate handling.

The export uses the local publishing database. It makes no external indexing request and reports no remote search latency.
