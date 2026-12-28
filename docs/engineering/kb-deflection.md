# Published knowledge answers

Part of #1 (R21-F03). The batch 1 administrator page manages R42 replicas in an isolated account namespace. Preview searches private replicas for an administrator. Never send a preview to a customer.

Use the authenticated `articles` collection under either `/api/v2/chartwebprem/kb-deflection` or `/api/v2/chartwebprem/r42-knowledge-base-autonomous-deflection`. Include the account ID in the query, `schema_version` 1 in JSON writes and `Idempotency-Key` on creation. A replica requires title and body. Pass optional tags and rules as arrays. PATCH and DELETE require the observed `expected_version`.

R42 sends the complete content, Lamport clock, bounded vector clock, stable delta ID and expected version to POST `articles/:id/delta`. Reload on conflicts. POST `articles/:id/compact` verifies the digest and retains causal ordering while discarding the delta list. The latest 256 delta IDs are retained between compactions. Always fetch the canonical snapshot by ID after reconnecting.

POST `articles/deflect` requires the portal ID and query. Only exact title and content matches to a currently published, indexable, public-locale article in the same tenant and portal can return a source. A missing passage, disabled portal or degraded circuit routes to an agent. Keep R42 context fresh by applying approved deltas after each publication. The candidate window covers the newest 50 replicas. Search across larger collections needs an agreed R42 retrieval contract. Never use the administrative preview endpoint as a customer-facing fallback.

After administrator authentication, POST `articles/ticket` with the schema version to obtain a five-minute subscription ticket for KnowledgeChangesChannel. Use a dedicated Action Cable consumer that decodes binary JSON frames. Treat each sequence as an invalidation, then catch up through GET `articles/stream` using Last-Event-ID. The signed ledger contains IDs, digests and versions. A sequence may be repeated or coalesced. Never log tickets. Use TLS for the dashboard, Action Cable and R42 ingress.

Deploy after the foundation tables, Redis and the signing secret. Existing drafts remain private during rollback. Stop the R42 publisher before retiring the endpoints.
