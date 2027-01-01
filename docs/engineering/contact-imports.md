# Import contacts into an existing inbox

Select R21-F19 in Batch 4. Open the dedicated import page for a lightweight view. Both pages use the same account administrator API. Choose a website or API inbox. Try the sample before uploading real data. Sample contacts use reserved addresses. Removing them requires the same fingerprint and no subsequent links, notes, messages or other activity.

Choose a template and map three different fields for email, name and external ID. Use UTF-8 CSV with a header or a JSON array of flat objects. All values must be strings. An upload may contain up to 250 rows and 128 KiB. Preview reports row numbers and invalid or duplicate fields without writing contacts. It does not reserve an email. A collision with a different live contact rolls back the current chunk and leaves the previous checkpoint intact.

## Runtime and recovery

Apply the foundation migrations and supply the audit key, Rails secret key base and Redis. Enable Sidekiq queues low and scheduled_jobs. The source is encrypted with a key derived from the Rails secret and account-specific request digest. Finish or discard incomplete imports before changing that secret. Completed imports remove the encrypted source. Avoid collecting request bodies in HTTP traces. No outbound message or payment is requested by the importer.

Both /api/v2/chartwebprem/onboarding-importer/imports and /api/v2/chartwebprem/zero-friction-importer-interactive-templates/imports accept account_id in the query. Use schema_version 1. POST dry_run for preview. POST to the collection with Idempotency-Key to store a validated checkpoint. PATCH a checkpoint by ID with expected_version and command start or pause. Each transaction rechecks the administrator, account and version. A worker commits up to 20 rows at once. The scheduled job requeues running versions older than two minutes if queueing was interrupted. A duplicate worker cannot advance an old version. Refresh on a 409. Restore Redis before resuming a paused job. A replacement administrator can pause and resume work after an operator loses access.

DELETE with expected_version removes an idle checkpoint. Live contacts are retained. Removing modified or attached samples fails atomically. Degraded mode limits preview to the basic template, blocks starts and pauses work at the next chunk. For rollback, stop new starts, drain or pause running imports, remove unused samples and deploy the prior app. The foundation tables remain intact.

## Verification

Run the importer service and request specs, the ContactImports component tests and the contact-import Playwright test against an isolated administrator and inbox with Sidekiq running. The browser checks a cold context and a reload against the 1.2-second paint budget for the dedicated page. Browser timings depend on the machine and network.
