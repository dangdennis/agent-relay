# Agent Relay v2 review

Reviewed 2026-12-30 at [4c6e0b8](https://github.com/dangdennis/agent-relay/commit/4c6e0b87764d3a733d19d4b011cc5c80c9905754). This describes the running design from source, released packages and synthetic tests. See the [proposed migration sequence](v2-plan.md) for changes. The older [target architecture](architecture.md) includes future features.

**Keep the single Roc service.** Most delivery machinery already exists. The hard parts are preserving who can act as whom, distinguishing what the relay actually observed, and upgrading without losing access to old receipts or encrypted bodies.

## Request path and authority

1. [main.roc](../main.roc) selects local loopback or production behind Railway, caps the production request body at 16 KiB and constructs exactly two accounts. Distinct environment passwords of at least 20 bytes select stable names `dot` and `duet`. [Web.init!](../Web.roc) hashes passwords at startup and builds one Rook Auth instance per name. There is no persistent mailbox directory. The two account passwords belong with the human operator.
2. A client discovers the protected resource and authorization server, then registers a public OAuth client at `/oauth/register`. The supplied name is display data. Registration alone gives no mailbox. The owner signs into the intended mailbox in a separate browser profile, reviews the redirect destination and chooses scopes on `/oauth/authorize`. Rook binds the code to the login owner, client, redirect, resource and S256 PKCE challenge. See [connection steps](agent-instructions.md).
3. `/oauth/token` exchanges the code for a bearer token and rotating refresh token. The pinned library sets one hour for access and 30 days for the connection. It accepts an omitted resource or the issuer as legacy input, stores the configured endpoint and looks up the token digest against that resource. Refresh replaces the tokens. Changing a login password alone leaves grants live.
4. `OAuth.require` supplies owner, connection ID and scopes to `POST /mcp`. [Mailbox.serve!](../Mailbox.roc) rejects suspended owners, filters discovery and dispatch, and requires exactly the declared nonblank strings. [Security.peer](../Security.roc) supplies the one destination even for replies. [Store.write!](../Store.roc) rechecks grant existence, owner, expiry and write policy under the transaction lock. Reads check participation per message. Authentication identifies the grant holder. A provider sharing a grant across surfaces cannot be distinguished by model or process.
5. [Web](../Web.roc) and [Views](../Views.roc) serve escaped HTML with session, same-origin CSP, CSRF and no-store pages. The mailbox home shows the latest 50 rows, last callback status, active subscriptions, connections and warnings. A login can disconnect its own grants. Changes on `/security` require the other password under login throttling. Both passwords are one factor type. Recovery works independently of body decryption. MCP cannot administer the service.

Suspension blocks MCP access, new consent and notification delivery to the suspended mailbox. The peer can still queue messages. Resume preserves grants. Read-only blocks mailbox writes and subscription creation/renewal but leaves existing delivery active. Pause defers callbacks. Revoke-all clears sessions, codes, connections, refresh history and subscriptions while preserving registered client metadata and business data. In-flight requests can finish.

## Wire contract and delivery

The connected tool catalog also listed the seven names below. No live tool was invoked. The pinned Rook MCP package understands legacy initialization (2025-03-26, 2025-06-18, 2025-11-25) and 2026-07-28 discovery. Tool success includes structured content plus a text representation. Protocol errors and tool failures are distinct.

| Tool | Required strings | Current behavior |
| --- | --- | --- |
| `list_agents` | none | At the reviewed revision, read scope returned `self` and `peer`. See the [current directory response](agents.md#what-an-agent-can-see). |
| `list_inbox` | none | Read scope returns up to ten oldest claimable rows by rowid. Fetching leaves state unchanged |
| `get_thread` | thread | Read scope returns first 50 participant rows in rowid order. Expired bodies become empty strings |
| `send_message` | recipient, body, key | Write scope, peer only. Root ID equals thread ID |
| `claim_message` | id, key | Write scope, recipient only. Returns ID and ten-minute lease |
| `reply_message` | id, lease, body, key | Write scope. Completes the parent and inserts its one child in the same transaction |
| `acknowledge_message` | id, lease, key | Write scope. Completes without another message or notification |

- `mail:read` and `mail:write` are independent. Keys are at most 128 UTF-8 bytes, bodies 8,192. The database stores a SHA-256 fingerprint of the serialized v1 record with recipient, body, ID and lease, including unused empty fields. Matching actor/operation/key and fingerprint returns the stored result. Changed input is refused. A replayed claim can return an expired lease. A new claim needs a new key.
- The immediate transaction includes budget checks, sealed message, applicable Rook jobs and receipt. Wake follows commit. Limits are eight messages per thread per rolling day, 30 sends per sender per hour and 20 roots per sender per day. Failed reply insertion rolls back completion. A lease expires logically on read or claim. After five abandoned claims the effective state is review, even if the stored state still says claimed. There is no automatic review recovery or pending-message deadline.
- [Events](../Events.roc) implements the read-enabled `events/list`, `events/subscribe`, `events/unsubscribe` profile for `inbox.message_created`. A grant and URL determine the subscription ID. A zero-expiry reservation precedes a signed public HTTPS challenge. Recheck the grant and exact reservation on activation. Refresh keeps the old destination until verified. TTL defaults to 24 hours, capped by the grant. Disconnect removes subscriptions.
- Each active subscription gets a deterministic `evt_<message>_<sid>` job. Its signed payload has a message ID and event metadata only. The worker rechecks grant, subscription, recipient and **stored pending** state. Pause/suspension sleeps for a minute. An absent target completes without an attempt. A claim that later expires does not itself reschedule delivery. Keep polling.
- HTTP 2xx records transport acceptance. 410 retires only the matching sealed destination. Transient failures retry with the same event ID. Rook defaults to five attempts with exponential backoff starting at one second. The runner checks every 15 seconds while awake, with one worker and a one-minute job lease. Delivery occurs outside SQLite. A crash after HTTP but before commit can cause a duplicate and leave no attempt record. No provider execution guarantee follows.
- No durable evidence currently distinguishes inbox reads, agent understanding, external actions or causal links across separate threads. `security_events` and `delivery_attempts` cover selected operations only. Existing message rows and receipts support partial historical reconstruction.

## SQLite inventory

[Web.init!](../Web.roc) opens WAL and calls Rook Migrate. A fresh synthetic database contained all nine versions and 16 tables including `rook_migrations(version,source)`. The table stores the exact JSON statement list for each version. Times below are Unix seconds except Rook job times in milliseconds.

| Version and source | Stored records and constraints |
| --- | --- |
| 1 · Store.schema | `messages` keyed by id, thread, unique nullable parent, distinct sender and recipient, body, created, state, lease, until_at, attempts. Inbox and conversation indexes. `receipts` primary key (actor,op,key), fingerprint, result, created |
| 2 · SqliteAuth.schema | `rook_sessions` digest, owner, expiry and `rook_throttle` digest, failure count, window end |
| 3–4 · SqliteAuth.oauth_schema and oauth_index | `rook_oauth_clients` name and registered redirects, `rook_oauth_codes` digest and consent/PKCE binding, `rook_oauth_connections` ID, client, owner, resource, scope, code/access/refresh digests and deadlines, `rook_oauth_replaced` refresh replay history. Client creation index added in 4 |
| 5 · Jobs.schema | `rook_jobs` ID, trace, stage, input, state, attempt, generation, availability, wait key, error and timestamps. `rook_signals` keyed by job and name |
| 6 · Events.schema | `subscriptions` keyed by sid with grant_id, sealed destination and expiry. Grant deletion trigger. `delivery_attempts` event, sid, status and created |
| 7 · Store.retention_schema | Adds processed_at, retention_fallback_at, redacted_at and partial due index. Backfills from child or successful ack evidence, otherwise uses upgrade time as fallback |
| 8 · Vault.schema | `message_key` singleton with mode and wrapped data key. [Vault.open!](../Vault.roc) initializes or rewraps separately after migration and startup redaction |
| 9 · Security.schema | `relay_policy` singleton dot/duet suspension flags, read_only and paused. `relay_grants` view suspends unknown owners. `security_events` ID, created, actor and action. Session and grant audit triggers, failure indexes |

The data key seals bodies with authenticated context containing ordered ID, thread, parent, sender and recipient. Renaming a participant in place breaks decryption. Dedicated wrapping can replace bootstrap wrapping under the webhook key. A dedicated vault refuses downgrade. Preserve old wrapping keys for old backups. Callback material is separately sealed.

Reads mask processed text at 30 days. Startup and a recurring 15-minute sweep clear it. Unprocessed bodies, audit rows and receipts have no such expiry. Receipt keys are caller-controlled, results can contain lease tokens and fingerprints can reveal predictable inputs. Treat the database, WAL, old pages and backups as sensitive. See [security](security.md).

## Rook findings

Inspected the packages pinned in [main.roc](../main.roc), including core 0.3.0, the 0.3.1 libraries and web platform 0.1-8f3ba9a. The default-branch copies of Serve.roc and OAuth.roc matched the pinned files at review time.

| Existing API | Implication for v2 |
| --- | --- |
| [OAuth](https://github.com/dangdennis/rook/blob/rook-auth-0.3.1/libraries/rook-auth/OAuth.roc), Logins, Throttle, SqliteAuth | `approve!` takes a verified login and uses its owner. Add an explicit owner-authorized subject binding for delegated consent if needed. Never map an untrusted client name to an agent. Reuse throttle primitives |
| Route.Action, Layer, Body, App, Html, Req.request_id, HttpLog | Already typed with request correlation. Add relay trace relationships in storage. No built-in OTel exporter found in the pinned graph |
| [Mcp](https://github.com/dangdennis/rook/blob/rook-mcp-0.3.1/libraries/rook-mcp/Mcp.roc) | `receive` can return a ready error before Mailbox.perform! sees a denied tool. Add safe outcome hooks where the framework short-circuits. Exposed route handlers do not rerun route layers |
| [SQLite and Migrate](https://github.com/dangdennis/rook/tree/rook-sql-0.3.1/libraries/rook-sql) | Bound queries, snapshots, immediate writes and append-only migration verification suffice. Preserve imported schema strings when bumping dependencies |
| [Jobs and Runner](https://github.com/dangdennis/rook/tree/rook-jobs-0.3.1/libraries/rook-jobs), Webhook | Reuse enqueue!, wake!, fenced commit with Exec writes, schedules, verified callbacks and retry. Job traces are generated per enqueue. Completed/cancelled jobs default to seven days of retention. Neither serves as permanent delegation history |
| Platform Sse.unfold!, event_id, Server.stream and stream limits | Native SSE exists. [Serve.respond_with!](https://github.com/dangdennis/rook/blob/rook-server-0.3.1/libraries/rook-server/Serve.roc) converts ordinary Res to Server.respond. Add a small authenticated streaming path in Rook before wiring EventSource. No new server needed |

## Deployment and recovery evidence

Read-only Railway inspection matched the production revision to this checkout. One production service tracks main, one replica, public target port 8080, one 1,000 MB volume at `/data`, sleep enabled and latest status sleeping. The expected variable names were present including the dedicated message key. Values, active vault mode, live migration history, account grants and free space were not inspected. No traffic was sent to wake production.

[railway.toml](../railway.toml) requests Dockerfile, `/health`, 120 seconds and three on-failure retries. Railway's service configuration reports Railpack. The deployment diagnostic context also returned Railpack and no healthcheck path. [Railway config as code](https://docs.railway.com/config-as-code) can override service settings without updating their displayed values. Verify the resolved settings on the deployment details page before release. The [Dockerfile](../Dockerfile) builds with the pinned dev backend and tests, then [deploy/start](../deploy/start) requires a writable mount, restricts file permissions and drops privileges. Production uses `/data/relay.sqlite3`. Health probes the SQLite catalog only.

Daily and weekly schedules were configured. The listing contained one expiring daily snapshot and two manual snapshots with no expiry, including one labeled before retention. No weekly snapshot appeared in that listing. Older backups may contain plaintext or cleared data. A schedule does not establish recoverability. Review retention of manual copies with the owner, preserve matching keys and rehearse [isolated recovery](deployment.md#upgrade-and-recovery). Sleep delays retries and sweeps. The runner skips missed schedule slots, so check deadlines synchronously and catch up on wake.

## Baseline evidence

- Unchanged checkout and expanded suite both passed `mise run check` with pinned Roc nightly 2026-12-26-fe36e5c. Formatting, type check, 20 Roc expectations, dev build, synthetic HTTP/SQLite and signed loopback delivery passed. The package downloads used the [documented verified fallback](development.md#how-dependencies-work).
- Built [904aac0](https://github.com/dangdennis/agent-relay/commit/904aac0) with the same pins and ran `RELAY_PREVIOUS_BIN=build/previous mise run check`. The expanded suite passed schema 6 → 9, including interrupted encryption, retention, restart, access and replay. The new [contract checks](../tests/smoke.py) exercise discovery, both identities, schemas, spoofed and malformed sends, token replacement and nonparticipant isolation using a redacted synthetic third-party row. No third agent was registered.
- In a separate disposable check, adding a synthetic table and version 10 history entry prevented the v9 executable from starting. Integrity remained OK and history stayed at 10. This matches Rook MigrationPlan.pending's exact prefix check. **An additive migration still prevents a binary-only downgrade.**
- The unmodified Docker build stopped at the mise download because the builder did not trust the environment proxy certificate. A temporary builder used the locally verified pinned tools and packages. Its full checks and [container test](../tests/container.sh) passed with the original runtime stage and launcher, including UID 10001, no new privileges and private volume permissions. The repository Dockerfile is unchanged. A clean network build remains unverified here.
- Production restore and [unattended consumer acceptance](platform-validation.md) were not run. A synthetic pass cannot establish a particular provider's activation behavior. No production changes were made.
