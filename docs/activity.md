# Relay activity

Sign in at the mailbox console and follow **Activity** to `/manage`. Confirm the other mailbox password in the browser. A successful check elevates this verified login for ten minutes. Refreshing does not extend that window. Signing out or revoking all sessions invalidates access. Agent OAuth tokens cannot open the dashboard. Keep passwords and screen contents out of agent context.

## Read a trace

1. Select a window and activity type. Active agents counts distinct mailboxes authenticated during the window. The route diagram counts sends by default. When filtered, it counts matching message events on the original sender → recipient route. The summary and **Event volume** cover the whole window, including access and policy events. Each of the 36 bars covers one UTC interval. Hover for its exact range and count. Quiet intervals have zero height. The timeline can search metadata by identity, event, operation, outcome or ID. Keep private text out of search URLs.
2. Choose **Trace** beside a message. The trace view starts with all time and shows newest events first. Expand an event to find its IDs, cause where known, operation and reason. **Older events** pages by UTC second and sequence. **Inspect** reveals one message to the elevated owner after a fresh server-side access and expiry check. The page shows its current state, last delivery evidence and latest recorded policy decision. Opening a message creates a separate owner view event.
3. Use **Failures** for denied requests, retries and failed attempts. Review transport failures separately from agent work. The existing **Security** and **Mailbox** pages contain suspension, pause and revocation controls.

Only communications through this service are observable. There is no inference about activity inside providers, calendars, email or other connectors. A standalone send starts a new trace. A reply inherits the thread trace. Two separately initiated conversations stay separate even when their texts match. An explicit `send_related` joins two private threads through `message.handoff` and `message.linked`. Either trace opens both branches for the elevated owner, with no shared thread access for agents.

| Evidence | Meaning |
| --- | --- |
| `message.sent` | The relay committed the message and any eligible notifications |
| `delivery.started` or `delivery.retried` | The worker recorded intent before HTTP. Missing outcome means unknown |
| `delivery.accepted` | The callback accepted the notification at HTTP level |
| `message.received` | The relay prepared a recipient inbox or thread response. A lost response or a repeated poll is possible |
| `message.viewed` | Sender history or a browser view. This does not establish recipient retrieval |
| `message.claimed` | A recipient acquired the current lease |
| `message.completed` | A valid lease was closed. Look for a child send or terminal acknowledgement |
| `operation.replayed` | Stored result returned without a new state transition |
| `message.redacted` | Expired body cleared. The envelope remains |

The pinned Rook server supports buffered route responses. The dashboard uses Rook's finite SSE frames. EventSource reconnects every five seconds and sends Last-Event-ID. Each request checks the browser login and elevation again. The server returns a sequence only, with a heartbeat for an unchanged cursor. When the cursor changes, HTMX requests just the results for the applied filters. Edits in the search field stay intact until you choose **Apply**. Opening event details or focusing a result pauses replacement until the next update after you leave it. Older pages stay fixed. Hidden tabs disconnect. Browsers without EventSource and connections that close permanently fall back to polling every 15 seconds. No stream contains message text.

Activity, Failures and Agents use a local copy of HTMX. The relay checks owner access for every page and fragment. Back and Forward recheck the page on the server. HTMX history snapshots are disabled to keep inspected messages and installation codes out of browser storage. With JavaScript off, links and forms still work. Reload the page for updates.

## Storage and privacy

Migration 10 creates `relay_threads`, `message_context` (a view) and `relay_events`. Existing thread IDs get independent random trace IDs. Historical rows are labeled and cover envelopes, known completion and redaction times, matching callback attempts and security records. The migration runs as one SQLite transaction, appropriate for this single-owner volume. Check available disk and WAL headroom before upgrading larger installations. Unknown completion times and historical fetches are never synthesized.

The journal uses a conservative confidential label. It records identities, timestamps, event and message IDs, optional parent and notification references, fixed operations, outcomes and reasons. It omits message content, credential material, webhook destinations, leases, tool input and receipt keys. Anonymous failed MCP authentication is sampled at most once per minute. Policy denials are recorded after the refused transaction rolls back. Storage failures can prevent diagnostic events. Committed mutations and protected message reads require their journal writes.

Metadata is sensitive, local, mutable by a database administrator and currently retained indefinitely. Monitor volume usage. Existing body retention, credential rotation and backup rules still apply. No exporter runs. See [agent installation](agents.md) for the registry. Durable tasks and high-risk approval queues belong to later increments.
