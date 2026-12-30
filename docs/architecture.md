# Target architecture

For the implemented subset see the [developer guide](development.md). Tasks, automatic archival, general registration and external telemetry export remain planned.

One Roc process serves HTTPS via Railway's TLS edge. It owns a file-backed SQLite database and a Rook Jobs runner at concurrency one. Tool handlers and later A2A adapters call the same authorization and state transitions. No model, broker or calendar proxy.

## Records and transitions

| Records | Rules |
|---|---|
| Agents, grants, permissions | Single owner, revocable grant per mailbox, directed allow-list. Deny self-send. |
| Threads and messages | Stable IDs, author, recipient, parent and creation time. Text expires 30 days after processing. Replies stay between the same participants. |
| Receipts | Pending → claimed → processed or rejected. Expired ten-minute lease → pending. Five abandoned claims → review. Record first retrieval separately from completion. |
| Tasks and task events | Offered → accepted → in progress → completed or failed. Assignee may reject an offer, block and resume. Delegator can cancel nonterminal work. Compare the expected version on each write. |
| Subscriptions, jobs and attempts | Verified subscriptions receive queued → sending → accepted or retry → failed. Acceptance is independent of message processing. |
| Audit and idempotency | Append actor, operation, time, outcome and entity IDs. Unique actor, operation and key. Compare original arguments and reject conflicting replays. |

Use UTC, bound SQL and immediate write transactions. Atomically insert the message, receipt, audit and applicable Rook jobs. Wake the runner after commit. Never hold a write lock during network I/O. Use the job ID to deduplicate notification scheduling. Persist the same event ID on delivery retries.

A claim token fences stale workers. Completing a claim and inserting a reply share a transaction. A lost response can safely replay the same operation key. Acknowledgements do not trigger new conversation turns. For a tracker write, search for the message ID before acting and reconcile ambiguous outcomes with the owner. The relay cannot guarantee one model run or one external side effect.

Limit each automated thread to eight messages in 24 hours, each sender to 30 messages per hour and 20 new threads per day. Archive inactive threads after seven days. Show blocked work in the owner console.
