# Billing and self-service portal (R21-F20)

Account administrators open ChartWebPrem → Batch 4 → R21-F20. The statement is a projection of accepted deliveries. Stripe owns subscriptions, invoices, collection, disputes and customer self-service. R07 owns the upstream meter and its durable retry queue. No local job issues a charge. F11 traces, F46 reopen exclusions and Captain's pending resolution records must never be counted as additional usage. Emit one stable event ID per final accepted outcome.

## Deployment and isolation

1. Apply migration `20261229214701`. Supply PostgreSQL, Redis and a private `CHARTWEBPREM_SIGNING_SECRET` of at least 32 bytes. Retain old verification secrets in the JSON array `CHARTWEBPREM_RETIRED_AUDIT_KEYS` during rotation. Flush the short-lived billing cache on key rotation.
2. Provision exactly one active account per Stripe customer through the trusted billing synchronizer, setting `custom_attributes.stripe_customer_id`. Keep a separate test database. Missing, duplicate or inactive bindings reject delivery. Never reassign a customer between tenants.
3. Start in test mode. Supply separate `CHARTWEBPREM_STRIPE_WEBHOOK_SECRET` and `CHARTWEBPREM_R07_METER_SECRET` values of at least 32 bytes each. Set `CHARTWEBPREM_STRIPE_PRO_PRICE` and `CHARTWEBPREM_STRIPE_ENTERPRISE_PRICE` to distinct price IDs. Use single-item, single-subscription customers. Confirm portal settings and set `FRONTEND_URL` to the HTTPS app origin. Supply `CHARTWEBPREM_STRIPE_API_KEY` only when portal creation is enabled. Keep secrets out of logs, client bundles and fixtures.
4. Verify signed R07 replays and a portal session using a sandbox customer. Verify an invoice, credit and cancellation against the provider console. Switch to a separate production configuration with `CHARTWEBPREM_STRIPE_LIVE=true` and matching secrets only after this drill. Watch for conflicts, throttles and delivery age.

## Endpoints and replay

Use either `/api/v2/chartwebprem/billing-entitlements/billing` or `/api/v2/chartwebprem/stripe-usage-metering-self-serve-billing/billing`. Machine requests require raw application/json of at most 256 KiB, no query string and a signature within 300 seconds.

- POST `/stripe` accepts Stripe snapshot events with `Stripe-Signature`. Subscribe to customer.subscription.created, updated and deleted, invoice.created, finalized, updated, payment_failed, paid and voided, and credit_note.created, updated and voided. Unrelated verified events return 204. Unknown prices, inactive states, cancellations and expired periods never grant paid capacity. The latest subscription by creation time wins. Cancellation is terminal for that ID. A tie between active and delinquent states favors delinquency.
- POST `/telemetry` receives the R07 projection of `contracts.telemetry.otel.v1`. Send integer epoch seconds in `X-R07-Timestamp` and the lowercase hex HMAC-SHA256 of that timestamp, a period and the exact body bytes in `X-R07-Signature`. Use a current signing timestamp on redelivery, preserving the original event fields. The meter is `accepted_operation` or `resolved_conversation`. Units are integers from 1 to 1,000,000. Example body follows.

```json
{"contract":"contracts.telemetry.otel.v1","tenant_id":42,"customer":"cus_Example","event_id":"outcome-184","meter":"resolved_conversation","occurred_at":1798754400,"units":1}
```

PostgreSQL commits each normalized signed receipt under the account lock. A first write returns 201. Exact replays return 200 with the same ID. Quarantine a 409 and compare the payload against the original event. Fix 400, 403 and 404 before retrying. Back off on 429 or 503. Replay outstanding provider deliveries after recovery. Replaying with a new ID can double-count usage.

Administrator requests require the authenticated session and `?account_id=<id>`. GET the base path for a UTC half-open period, totals and up to 20 invoices. Quotas are 1,000 free, 50,000 Pro and 1,000,000 enterprise units. Amounts remain in the invoice currency's minor unit. Issued notes adjust the corresponding invoice once. Voided notes do not reduce the total. GET `/stream` with the last receipt ID in `Last-Event-ID` to resume short SSE batches. POST `/portal` with `{"schema_version":1}` and a stable `Idempotency-Key` for a retry. The server derives the customer, actor and return URL. The Stripe SDK uses 1.5 s connect and 5 s read/write timeouts with up to three retries. Only HTTPS sessions on billing.stripe.com are accepted.

## Recovery and rollback

Use `Chartwebprem::RuntimePrimitives::TenantDegradedRegistry.new.set(account.id, true)` to freeze deliveries and portal creation for one tenant while retaining statement reads. Set it to false after reconciliation. Removing the portal key also disables self-service. Redis failure denies operations with 503. After recovery, signed plan entries refill from PostgreSQL and expire within 60 seconds or at the period boundary. A changed subscription version invalidates older entries.

For rollback, pause both providers, drain in-flight requests, snapshot receipts and restore the previous app release. Retain the table for replay and audit. Reversing the migration drops the table and is appropriate only on an empty or backed-up installation. Rehearse up/down/up on an isolated database. Use disposable test users and a single Pro fixture named `cus_Browser` with no current usage when running `billing-overview.spec.ts`.
