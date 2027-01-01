# Sealed vault deployment

This adapter accepts only packages sealed by an R08 client. Rails has no decryption route and receives no group secret. Use the owner's client for encryption and opening downloads. The R08 and R22 operators must confirm the integration contract before rollout.

Apply migration 20261229084724. The foundation state holds ciphertext. A unique per-account vault identifier and highest accepted epoch survive erasure. Provision the current and retired audit keys. Keep the retired signing key until all live metadata has been signed through legitimate rotation. Use TLS throughout and keep reverse proxies from recording request bodies.

## Trust and permissions

Set CHARTWEBPREM_R08_SIGNING_PUBLIC_KEY to the owner's RSA public PEM (at least 2048 bits). No private key belongs on the server. Set CHARTWEBPREM_AUTHZED_ACCOUNTS to comma-separated numeric IDs. Provide CHARTWEBPREM_AUTHZED_TARGET as host and port, and CHARTWEBPREM_AUTHZED_CA, CHARTWEBPREM_AUTHZED_CERT, CHARTWEBPREM_AUTHZED_KEY and CHARTWEBPREM_AUTHZED_TOKEN_FILE as restricted local file paths.

Administrators must pass local membership checks and a fully consistent CheckPermission on account TENANT:ACCOUNT for user TENANT:USER. Use vault_read for metadata and ciphertext download, vault_write for upload, rotation and deletion. Only denials are cached, for 60 seconds. The deadline is 350 ms. Missing enrollment, unavailable Redis or a tenant outage locks the vault. Restore the provider and retry. There is no plaintext fallback.

## Wire format

Batch 4 exposes R21-F18. Both /api/v2/chartwebprem/e2ee-vault/secrets and /api/v2/chartwebprem/r08-zero-knowledge-e2ee-sensitive-vault-mode/secrets require account_id in the query. GET lists metadata. GET by record UUID returns a package. Only open a downloaded package in the trusted owner client.

The JSON file contains only ciphertext (standard Base64 of 32–98,304 bytes) and attestation (compact RS256 JWT). Required claims are iss R08, aud R21, sub as operator ID string, tenant_id as a string, purpose r08.openmls.application.v1, vault_id as a lowercase UUID, epoch, version, sha256 of raw ciphertext, iat and exp. The lifetime must be at most 300 seconds. The local signed digest binds the persisted package independently of the upload window.

Send schema_version 1 on writes and Idempotency-Key on POST. Start at version 1. For PATCH include expected_version and a new signed package with the same vault ID, next version, increased epoch and new ciphertext. Refresh after conflicts. DELETE requires expected_version and leaves a tombstone. It cannot erase a client's independent copy or immutable backups.

## Drills and reversal

Test owner export and rotation in staging, revoke access and confirm the next download and write are denied. Exercise a provider outage, cross-account upload and simultaneous rotations. The sealed-vault browser test expects an isolated unenrolled account. For rollback remove enrollment, keep the vault locked and restore the preceding application. Preserve the tombstones. Reverse the migration only on an unused installation.
