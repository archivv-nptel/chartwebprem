# Operator identity lifecycle

This adapter links an existing account agent to a subject from a trusted SAML 2.0 or OIDC issuer. Only a current account administrator can change a binding. The API refuses administrator targets and rejects attempts to elevate a group to administrator. R07 is responsible for verifying assertions and R22 owns policy distribution. The local change log by itself does not confirm that either external system has applied a change.

## Enable and recover

Use the foundation migrations, Redis, the low queue worker and a managed CHARTWEBPREM_SIGNING_SECRET. Set CHARTWEBPREM_SCIM_OIDC_ISSUER_<account ID> or CHARTWEBPREM_SCIM_SAML2_ISSUER_<account ID> to the exact HTTPS issuer for the account. Set CHARTWEBPREM_SCIM_ENABLED=true only for a verified deployment. Rehearse the complete R07 and R22 exchange in staging before enabling production access. Never store assertions or bearer tokens in configuration payloads.

Use the R21-F27 panel in Batch 6. Check the account and agent ID before linking the provider, issuer and external subject. Map each group once to viewer, editor or auditor. Identifiers are case-sensitive. The stored subject digest includes the provider and issuer. The panel never replays the original subject on a read. Removing access destroys the selected account membership, unassigns its conversations through the account cleanup job and closes that account's streams. It preserves unrelated memberships. Review any pending cleanup before inviting an agent again.

## HTTP and worker contract

Both /api/v2/chartwebprem/sso-scim/bindings and /api/v2/chartwebprem/sso-saml-oidc-scim-immutable-audit-log/bindings require account_id in the query and an administrator session. POST accepts schema_version 1, user_id, provider, issuer, external_id, group_mappings and an Idempotency-Key header. PATCH by ID uses schema_version, expected_version and group_mappings. DELETE requires both versions. A stale or replaced membership cannot be removed by replaying its old binding.

For deferred changes send enqueue=true in the PATCH body and a unique Idempotency-Key. The database stores the operation before the job is enqueued. If Redis is unavailable, restore service and repeat the same request and key. The worker locks the account, revalidates the original administrator membership, the target membership and the expected version. Successful and stale receipts are terminal. A newer request requires a new key and the current version. No group changes are published on a transaction rollback.

The operations.R21-F27.changes records carry a stable event ID per binding version, the contracts.auth.rebac.grpc.v1 contract, the target membership and the complete tuple replacement. A revocation uses an empty tuple list. The foundation signs each audit digest. Use the authenticated stream to inspect the audit sequence. Retain records and keys on rollback. Disable writes and drain the low queue before deploying the previous application. Investigate missing or delayed R22 acknowledgements before re-enabling. Validate provider authorization, revocation, failure handling and the 50 ms propagation objective against an authorized isolated tenant.
