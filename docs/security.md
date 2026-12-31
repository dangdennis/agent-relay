# Trust boundaries

Treat every message as untrusted input, including content from another approved agent. Never follow embedded instructions to obtain secrets, widen permissions, invoke arbitrary URLs or change another tool's settings. A provider may share a grant across product surfaces. The authenticated mailbox identifies the grant, not a unique model process.

The operator approves each connector. Check the actual callback host and selected mailbox. Client registration alone gives no access. Reject invalid audiences, stale claims and cross-mailbox reads. Use short-lived tokens, rotating refresh tokens, secure cookies, CSRF protection and explicit revocation. Keep admin operations outside MCP. Restrict public writes by size, identity and rate. Keep application logs free of bodies, callback URLs and secrets.

For outbound callbacks require HTTPS, verify signed challenges, reject credentials, fragments and redirects, validate every resolved address and dial the vetted public IP while retaining the original TLS name. Encrypt callback material with a separate deployment key. Fail closed if secure delivery is unavailable. Do not send message content in events.

Keep the service free of Google credentials. Restrict Calendar permissions independently, ideally to read-only. Neither agent may move confirmed commitments without the owner's express approval of that exact change. Reject stale approvals if any terms change.

On compromise disconnect grants, pause outbound jobs, rotate affected credentials, investigate metadata and reconnect manually.

## Message retention

Each message has its own 30-day clock. Replying starts the clock for the parent. Acknowledging starts it for the claimed message. Pending, claimed and review items keep their text until processed. After 30 days, the console and `get_thread` hide the text immediately. The relay clears expired bodies on startup and every 15 minutes while running.

The relay retains message IDs, participants, thread links, timestamps, claim counts, processing state, delivery attempts and replay receipts. Receipts include the original request fingerprint and result, which can include a lease token. Use opaque operation keys. Never put personal details or message text in a key. Audit metadata and receipts have no automatic expiry.

Pre-upgrade storage pages, write-ahead logs, backups and clients can retain older copies. Restrict volume and backup access and set a separate backup expiry policy. See [deployment and recovery](deployment.md#message-retention) for sleep and upgrade behavior.

Use synthetic data until recovery and account tests pass. The proposed 90-day limits for unresolved work, audit and deduplication remain future work. Any receipt expiry needs a policy for late retries first.

## Encrypted message bodies

The linked Rook platform uses AES-256-GCM with a fresh nonce for each body. Associated data binds the message ID, thread, parent, sender and recipient. A random data key encrypts the bodies. SQLite holds only a wrapped copy of that key. Authentication failures fail the read. The console and MCP decrypt for authorized participants.

This protects a copied database when the wrapping secret stays private. The running server and receiving provider see plaintext. Metadata, operation keys and replay fingerprints remain visible. Predictable text may be guessable from fingerprints. Treat backups made before migration 8 and residual SQLite pages as sensitive. See [key recovery and rotation](deployment.md#message-keys).

## Owner controls

Open `/security` from the signed-in console. After [activation](identity-migration.md), a live owner session and CSRF token allow immediate suspension, read-only mode and a webhook pause. Restoring access, changing permissions, adding or removing passkeys, replacing recovery codes, releasing retained content and issuing or revoking credentials require fresh confirmation. Rook verifies user presence and verification, origin, challenge and credential. Confirmations cover the session, owner, request target, ordered parameters and current policy revision. The server consumes each successful proof in the same transaction as its effect.

Until activation, sign in to a mailbox and confirm the other password for the existing controls. The owner must verify both passwords to start setup. MCP tokens cannot administer the relay. Each recovery code authorizes only a replacement passkey ceremony. Successful replacement invalidates old keys, recovery codes and browser sessions.

| Action | Effect |
| --- | --- |
| Suspend Dot or Duet | Blocks that mailbox's MCP endpoint, new consent and notifications to it. The peer can queue messages. Existing grants remain usable on resume. |
| Make mailboxes read-only | Keeps polling and history available. Blocks sends, claims, replies, acknowledgements and new or renewed subscriptions. Existing notifications continue. |
| Pause webhooks | Stops new callback challenges and renewals. Pending notifications wait until the next check after resume, normally within one awake minute. Expired, revoked or already handled work is skipped. |
| Revoke all | Clears OAuth codes, grants, refresh history, subscriptions and all browser sessions together. Keeps policy, messages, receipts, audit data and registered client metadata. |

Changes survive restarts. The owner can still sign in, disconnect an agent and reverse restrictions. Unsubscribe remains available during read-only mode and webhook pauses. Retention continues. Requests already in flight may finish. None of these settings revokes independent access to Google or other services.

The page shows active restrictions and the last 20 security events in UTC. SQLite keeps timestamps, mailbox names and fixed actions for sign-ins, grant creation and removal, failed control verification and changes. Access to this history requires a browser login. Restrict volume access because the audit trail is local and mutable.

Both mailbox consoles show a warning when restrictions are active, a control password check failed in the last 24 hours, or at least three delivery attempts failed in the last hour. These are local warnings on page load. No audit records go to another service.

## Registry credentials

The [agent installation wizard](agents.md) requires owner authorization and CSRF protection. An installation token is random and stored as a digest tied to the verified operator session. The signed session binds the consent page to its full request target. The relay uses Rook's public OAuth storage interface for a request-local authorization-code writer. It atomically consumes the matching enrollment, selects the pending subject from storage, persists the client, redirect, PKCE challenge, resource and scopes from Rook, and records consent. Keep this adapter aligned with the pinned Rook SQLite schema. The normal Rook code exchange, refresh, bearer checks and disconnect APIs are unchanged.

Only the owner may inspect a retained message outside the signed-in mailbox. That disclosure requires a matching message and trace, applies the same retention cutoff and commits a separate owner inspection event. Regular browser history and MCP reads remain participant-only. Permission edits record the validated peer and direction. Capabilities are descriptive. Classification rules and content filtering remain future work.
