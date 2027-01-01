# Attachment OCR

Set CHARTWEBPREM_OCR_ENABLED=true only after configuring HTTPS CHARTWEBPREM_R43_URL and CHARTWEBPREM_R34_URL and the corresponding CHARTWEBPREM_R43_TOKEN_<account_id> and CHARTWEBPREM_R34_TOKEN_<account_id> in secret storage. Use separate tokens with at least 32 bytes. Keep CHARTWEBPREM_SIGNING_SECRET stable for encrypted results. Disable the flag to stop new scans.

An administrator supplies a ticket attachment ID. R43 receives the bounded original. R34 only receives the approved reference and integrity metadata. Reject a mismatched tenant, content digest, contract or invalid response. The dashboard displays escaped table text and normalized word boxes. Removing a result leaves the source intact.

Before rollout, run both adapters against the deployment endpoints with clean and quarantined test attachments. Record latency by engine and check the account boundary and timeout retry in a browser.
