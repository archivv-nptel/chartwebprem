# R42 context queries

In Batch 6, an account administrator chooses a published seed and a depth of one to three. Both /api/v2/chartwebprem/lightrag-graph/context and /api/v2/chartwebprem/r42-lightrag-multi-hop-context-enrichment/context accept the account_id query selector. GET lists up to 100 visible seeds. POST accepts schema_version 1, seed_article_id and max_hops. The default depth is two.

Set CHARTWEBPREM_R42_URL to the operator-approved HTTPS graph endpoint and provision CHARTWEBPREM_R42_TOKEN_<account ID> in secret storage. Confirm contracts.rag.graph.http.v1 with R42 before enabling. The request includes tenant, actor, seed, depth and edge limit. Only integer endpoints and relations related, cites or follows are valid. A response must echo the contract, tenant and seed. Oversize, mismatched and malformed edge sets must never supply citation text.

The graph is bounded to 1,000 edges, 256 KiB and 100 reachable results. Enrichment only follows paths whose endpoints remain published within the selected portal and pass ArticlePolicy. The server resolves titles from PostgreSQL after the provider call. Operator credentials and article content stay outside the event payload. Degraded mode or a network timeout restricts the result to a single local hop in the same category and locale. A missing category yields no results.

For rollback, remove the endpoint from the application environment, restart workers and verify the degraded indicator. Exercise a revoked intermediate article and repeat the two-hop latency measurement on the authorized R42 environment before rollout.
