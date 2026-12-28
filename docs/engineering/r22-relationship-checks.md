# R22 relationship enforcement (R21-F09)

The authenticated accounts API keeps local membership, MFA, native permissions and Pundit checks. Enabled accounts additionally require a fully consistent Authzed CheckPermission decision. An administrator simulation in ChartWebPrem batch 2 cannot grant live privileges. This feature covers account resources and account-scoped controllers, including conversation reads, mutations and nested message actions. Other entry points such as direct uploads, public widgets and independent background services need their own owner-specific policy review.

## Provisioning

Configure CHARTWEBPREM_AUTHZED_TARGET as the deployment host and port, and CHARTWEBPREM_AUTHZED_CA, CHARTWEBPREM_AUTHZED_KEY, CHARTWEBPREM_AUTHZED_CERT and CHARTWEBPREM_AUTHZED_TOKEN_FILE as secret file paths. R22 owns credentials and the relationship graph. Enable a pilot tenant in CHARTWEBPREM_AUTHZED_ACCOUNTS, a comma-separated set of decimal account IDs. An empty list selects standalone mode. Malformed lists and missing credentials fail closed. Members without a local user identity are denied in enabled accounts.

Provision subjects of type user and resources of type account or conversation. IDs combine the tenant, a colon and the internal numeric resource ID. Do not use a conversation display number in the graph. Grant account read for safe methods, write for others, list_conversations for aggregate data and create_conversation for new conversations. The list permission authorizes the native filtered collection. Provision it only for users entitled to that scope. Individual conversation actions also require read or write on the specific ticket.

Allow only explicit HAS_PERMISSION responses with a nonempty checked_at ZedToken. Unknown, conditional and missing decisions never grant access. Reads cache only denials for up to 60 seconds. Every mutation requires a new decision. The client deadline is 350 ms per call. The tenant breaker opens at five failures in 30 seconds. Keep Redis available. Expect a 403 denial, a 429 rate limit or a 503 dependency error. Do not retry business writes without verifying their effects.

## Changes, verification and recovery

Set CHARTWEBPREM_AUTHZED_PUBLISHER_ID to a dedicated administrator identity authorized to publish R22 invalidations. POST JSON with schema_version 1 and zed_token to /api/v2/chartwebprem/r22-authzed-rebac-tenant-isolation/previews/invalidations using authenticated account_id and a unique Idempotency-Key. The persisted event contains the token digest. A worker rechecks the publisher's role and R22 authorization before changing the denial-cache generation. Lost queue notifications are recovered from PostgreSQL once per minute. The same UUID is safe to deliver twice. A revoked publisher cancels its pending changes. New grants still become visible after the denial TTL.

Under the same previews prefix, administrators can create, inspect, replace or remove preview tuples using subject, relation, object_type and object_id. Updates and deletes require expected_version. POST check tests local reachability over at most 100 recent previews with a 16-hop bound. POST replay verifies stored checksums and requeues the tenant's pending invalidations. GET stream provides audit updates. The rebac-isolation alias accepts the same operations.

Deploy after the foundation schema with the medium queue and scheduler. Before enabling clients, validate account and ticket ID mappings, grant revocation, caveats, worker access, breaker recovery and latency against the intended R22 namespace. For rollback keep enforcement in place until the tenant owner approves a return to standalone RBAC. Removing the account from the opt-in list removes the additional relationship check.
