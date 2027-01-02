# Supervised conversation runs

Set CHARTWEBPREM_AGENT_TOOLS to inspect,private_note on all workers. An empty allowlist suspends execution. No external credentials are needed. The two plans are fixed, bounded sequences. Operators review the plan before separate approval and each step. Only aggregate message counts, status and a private handoff note are supported. No public response or external charge is issued.

Every transition validates ticket visibility, account membership, creator and expected version. A disabled tool leaves the last committed checkpoint unchanged. Re-enable and retry after verifying scope. Cancel and replan when the public thread changes. The private note and completion receipt share a database transaction. Confirmed units describe outcomes only and do not create invoices. Disable execution by clearing the allowlist and restart workers.
