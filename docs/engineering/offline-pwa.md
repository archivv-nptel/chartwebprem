# Offline replies

Register a device online. Enter a conversation display number and its last message ID, then save a reply. IndexedDB holds one encrypted pending item per account, actor and device. The AES-GCM key comes from the private device response and is never persisted by the client. Keep the signing secret stable. After a reload, authenticate to recover pending work. Offline logout immediately requests queue deletion even when the remote logout fails. No private API response enters the service worker cache.

Review the reply before explicit delivery. The transaction includes the message and the idempotency receipt. A changed thread or device revision prevents delivery. Review the new thread, discard the stale item and prepare a new reply. Purge pending items before rotating the signing secret or removing a device.

Browser alerts use the existing /sw.js and authenticated push subscriptions. Provision VAPID through the existing deployment secret configuration. Disabling the subscription affects this browser. A cold page load still requires connectivity. Rehearse logout, account switch, recovery, push and the Lighthouse budget over HTTPS before enabling the feature.
