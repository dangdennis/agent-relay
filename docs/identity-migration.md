# Migrating Dot and Duet to passkey administration

**Planned work from schema 11.** Start with the [identity model](architecture.md#one-sign-in-two-existing-connections). The owner signs in once to manage the existing OpenAI and Anthropic connections. Clients keep their current MCP setup, OAuth authorizations, mailboxes and delivery paths. No passkey has been enrolled by this plan.

## What changes for the owner

1. Open the relay on its current HTTPS hostname. Verify both existing mailbox passwords once to claim the personal organization. No credentials belong in chat.
2. Register a passkey, sign in with it in a fresh browser session and save recovery codes offline. Add a second passkey where possible.
3. Review **My agents**. Confirm which grants belong to Dot and Duet, their permissions, subscriptions and any existing restrictions. Flag discrepancies before switching.
4. Confirm the switch with the passkey. Use it for future administrative access and sensitive changes. Existing ChatGPT and Claude connections should continue without a new consent prompt. A new chat requires no enrollment.

A lost, expired or previously revoked grant cannot be revived by migration. If a provider requires new authorization, handle only that connection through the [exception process](#when-a-client-requires-new-authorization). Grant expiry is independent of owner migration. Check the remaining lifetime before scheduling the switch and leave time for normal refresh. Keep the migration open until the owner has evidence for both connections.

## Invariants

| Preserve | Reason |
| --- | --- |
| Exact public origin, OAuth issuer, discovery and token endpoints, redirect registrations, resource audience, PKCE, scopes and `/mcp` | Existing client configurations and refresh requests depend on these values. |
| `agents.id`, OAuth `owner`, grant ID, client ID, token digests, expiry and `rook_oauth_replaced` | The authenticated mailbox, rotation and refresh replay detection must survive. A human ID must never be the subject of an MCP grant. |
| `dot` and `duet` participant strings, envelope IDs, keys, thread links, trace IDs, leases, operation fingerprints and original receipts | [Vault](../Vault.roc) authenticates participant fields. [Store](../Store.roc) scopes replay by actor, operation and key. Renaming a participant could prevent decryption or duplicate a write. |
| `subscriptions.sid`, `grant_id`, sealed destinations, deadlines, job IDs, attempt history and pending work | [Events](../Events.roc) deletes subscriptions on grant deletion. A replacement grant cannot silently inherit the original subscription. |
| Effective routes, global read-only and webhook pause flags, per-agent restrictions, processing and retention timestamps | Cutover must not re-enable anything, extend access or reset a retention clock. |

**Adopt grants in place.** Never use `Registry.change!` with Rotate or Revoke, `Security.change!` with revoke-all, or delete and reinsert a grant as a migration step. Browser logout and retirement must target browser sessions only. Preserve ordinary OAuth refresh and expiration throughout.

## Staged implementation

Ship each stage as a separately reviewable change. Keep schema support, owner activation and credential removal independently testable. Use one Roc service and the existing SQLite volume. All version numbers after 11 are provisional until the release history is checked.

### 1. Freeze the current contract

- Record the deployed revision and applied migration statements. Build the previous binary from that revision. Schema 11 at `e55e2b4` is the reference fixture. Extend [the upgrade harness](../tests/smoke.py) first. Its release version skips the rollback exercise for versions outside 9 and 10. Require a positive assertion that the v11 path ran.
- Build synthetic fixtures for both mailboxes, a third registered connection, multiple grants for one mailbox, different scopes, an unused authorization code, a replaced refresh token, a suspended mailbox, a pending claim, a redacted message, a live signed callback and a queued retry. Include a polling-only connection.
- Capture authorized tool lists, arguments, response shapes, discovery metadata and policy outcomes. Include the seven original tools and the route-dependent discovery and handoff tools. Test access and refresh before upgrade. For a live rollout collect only redacted counts, health and operational evidence. Never export credentials or database contents into a report.

**Exit** — The previous binary passes the reference exchange. The test fails on a changed identity, missing subscription, broadened permission or skipped migration.

### 2. Add ownership without changing access

Append a migration in [Web.init!](../Web.roc). Preserve applied migrations 1–11 byte for byte. The local password-based account draft is superseded. Skip that draft when upgrading the released service. If a database already records a draft migration, verify its exact lineage and use an explicit forward migration or stop. Never reuse an applied number for different SQL.

| Proposed storage | Constraint |
| --- | --- |
| `users`, `organizations` | Create one unclaimed organization with an opaque ID. Atomically bind its single owner on successful setup. Store a durable access mode and revision. |
| `organization_agents` | Unique agent foreign key, organization foreign key and connection policy. Backfill every known registry row exactly once, including disabled and testing rows. Require the verified organization on all future inserts. |
| `passkeys`, `passkey_challenges`, `recovery_codes` | Unique credential IDs, user references, opaque verifier state and revocation. Store purpose, binding digest, deadline and expected action for pending challenges. Store only recovery code digests. |
| Connection settings | Persist peer response format, permitted subscription behavior and suspension semantics as data. Keep compatibility independent of provider names. |

Join each existing `rook_oauth_connections.owner` to exactly one `agents.id` and organization. A registry entry may have zero or several authorizations. Validate each grant and subscription separately. A missing, duplicate or conflicting mapping blocks activation. Never infer ownership from a provider label or external ID. Keep unrecognized grants denied.

Prepare a schema-compatible fallback build before enabling owner access. Compare the proposed decisions with the current ones on each fixture. During the transition, cover new grants through their existing owner reference and create an ownership link in the same transaction as each new registration. Reconcile again under the switch transaction to catch concurrent changes.

[The current refresh trigger](../Journal.roc) records the mailbox only. For migration evidence, track a grant-specific last refresh time in a private local table keyed by grant ID, updated transactionally on token rotation. Compare the original grant mapping and before/after timestamps locally. Expose only a continuity result per connection, never token digests or raw grant IDs. Do not fabricate evidence for prior refreshes.

**Exit** — Compare old and new results for both connections individually. The counts, bindings, restrictions, unchanged ciphertext and receipts agree. Roll back an injected mid-migration failure and retry cleanly.

### 3. Build passkey sign-in and recovery

The [pinned packages](../main.roc) include [Rook Auth 0.3.1](https://github.com/dangdennis/rook/tree/rook-auth-0.3.1/libraries/rook-auth). Use `auth.Passkeys` and `pf.WebAuthn` for registration and assertion verification. `Logins.start!` currently requires `PasswordHash.Verified`. Add a small upstream Rook API that issues a session from a verified passkey proof bound to its user. Preserve the password API for transition. Pin and test the compatible release. Never manufacture a password proof or accept a client-supplied user ID as verification.

- Bind the relying party to the [existing HTTPS origin](architecture.md#human-access). Use a trusted test HTTPS origin and virtual authenticator locally. Rook rejects a plain HTTP origin for passkeys. Keep the HTMX shell and self-host the small browser script for credential creation and assertion. Check registration payloads against the current 16 KiB request limit before rollout.
- Verify both mailbox passwords with the existing throttles, CSRF and origin checks. Bind setup to a short-lived browser session. For an empty installation use a private single-use setup secret supplied by the operator. No open first-visitor signup.
- Store pending state server-side. Require user verification, the right browser binding, purpose and owner, and Rook's three-minute deadline. Look up the saved credential by ID. Consume the challenge and persist the credential or counter update together. Only one claim can win. Verify a fresh assertion before granting administrative access. Rotate the browser session after verification and recheck account status on every request.
- Support multiple passkeys, one-time recovery codes shown once and a tested loss-of-device flow. A recovery code opens only a rate-limited re-enrollment session. Prevent removal of the last usable passkey outside recovery. Require new passkey registration and a successful assertion, replace recovery codes and invalidate old sessions and lost credentials. Never restore password login through recovery.
- Require a fresh assertion for the [listed sensitive actions](architecture.md#human-access). Bind it to the exact change, version and current session. Revalidate and consume once under the operation's write lock. Expire or invalidate proofs on logout, policy change or revocation. Audit outcome and target without credential material.

**Exit** — Test wrong origins and relying parties, expired and replayed challenges, two racing claims, swapped sessions, unverified assertions, CSRF, stale confirmations, recovery races and throttle behavior with and without a trusted proxy. Verify sign-in after restart and recovery with the first authenticator unavailable.

### 4. Move administration and consent

- Route sign-in to **My agents**. Scope [Web](../Web.roc), [Registry](../Registry.roc), [AgentsPage](../AgentsPage.roc), dashboard queries, inspector, enrollment, security controls and live updates to the verified owner and organization. A browser session cannot call MCP. A bearer token cannot access management. A direct URL, stale HTMX request or open event stream cannot bypass revocation.
- Rook OAuth normally derives the code owner from the browser login. Extend the existing [one-use enrollment writer](../Enrollment.roc) so every owner approval resolves an explicitly selected connection within the organization. Recheck the session, target, consent request, client, redirect, PKCE, resource, scopes and confirmation. Consume the enrollment and store the code atomically. Remove the direct mailbox approval branch at cutover. No code may name a human as its MCP subject.
- Allow explicit reauthorization of an existing connection with fresh confirmation. Preserve requested scope limits. Distinguish this from a new installation in testing. Scope grant listing and disconnect operations by organization, selected agent and grant. Rook's browser-owner helpers alone would target the human.
- Bind each newly registered connection to the organization, default to no peers, and keep the isolated [probe](../Probe.roc) before activation. Two setups with the same provider or account hint remain separate. Repeated sessions on one authorization share its mailbox and limits.

**Exit** — A synthetic second organization cannot enumerate, inspect or change the first. Race consent with suspension, logout and revocation. Confirm the resulting MCP subject, scope and isolation. An owner can contain a compromised agent even if another passkey prompt fails.

### 5. Retire the special cases

Preserve behavior through data-driven compatibility settings. Keep historical schema text intact. Introduce new views and replace obsolete triggers in a new migration where needed. Review every consumer before switching.

| Current dependency | Target behavior |
| --- | --- |
| [RegistrySchema](../RegistrySchema.roc) and [Security](../Security.roc) read separate `relay_policy.dot` and `duet` flags | Copy the latest effective restrictions under lock. Enforce suspension for requests and callbacks. Preserve the existing ability to queue mail for a suspended original recipient. Keep read-only and pause controls effective. |
| [Mailbox](../Mailbox.roc) and `Security.peer` select the original pair | Preserve `list_agents` results `{"self":"dot","peer":"duet"}` and the inverse, original tools, arguments and receipt semantics. Scope further peer discovery to authorized routes. A compatibility response grants no send permission. |
| Registry and UI reject edits for seeded IDs | Apply the same checked lifecycle actions to all connections. Keep existing IDs reserved, existing routes intact and display names editable. A reply still targets the leased message's sender and requires the reverse route. |
| `create_probe` and callback destination checks branch on names | Create probes for testing enrollments only. Preserve original multi-subscription registration and renewal rules per connection, signature checks, polling and retry behavior. Never force a live agent through a new test inbox. |
| [Startup](../main.roc), login and management require mailbox passwords | Allow passkey-only startup after the switch. Replace password elevation with action-specific confirmation. Remove live name-based exceptions from consent, administration, delivery and emergency controls. |

**Exit** — Drive identical policy fixtures through a synthetic connection with an unrelated ID. Check grants on reads, writes, replays and final dispatch. Verify all old scopes, denials, directory results, subscription renewals and expiry. Old names may remain in immutable migrations, fixtures and compatibility data.

### 6. Switch and verify

Use a persistent organization state machine. In **unclaimed**, only the existing controls and protected bootstrap work. In **enrolled**, the owner can verify directory access and recovery while the old policy remains authoritative. In **passkey only**, all administrative entry points require the new owner session. Each transition checks the previous state and revision. Missing state after migration is an error. Neither a restart nor restoring the password variables can reopen setup.

1. Run the [release rehearsal](#rehearsal-and-rollback), verify the fallback and take a fresh consistent Railway volume backup with matching keys. Allow for the usual single-replica restart. Check the existing origin, discovery, database integrity and available WAL space.
2. Verify the enrolled passkey from a fresh session and confirm recovery readiness. Compare old and new policy decisions for Dot, then Duet, while existing clients keep using their grants. Resolve any differences before proceeding.
3. Require a fresh owner assertion. Briefly serialize administrative changes. Drain or expire pending legacy consent and enrollment flows. Preserve already issued, valid OAuth codes under their original constraints. Under one write lock recheck ownership, mappings, policy and recovery readiness, commit passkey-only mode, retire old browser sessions and elevations, and record the switch. Reject stale in-flight legacy approvals. Do not revoke machine grants.
4. Run the [non-destructive validation](platform-validation.md#connection-migration-checks) separately for Dot and Duet. Include normal token renewal, an authorized synthetic exchange, response replay, polling and applicable callback evidence. Observe actual provider refresh or mark it pending. Do not infer renewal from an unexpired token.
5. After both pass, remove mailbox login and password configuration requirements from startup, local setup, fixtures and operating guides. Remove `DOT_PASSWORD` and `DUET_PASSWORD` from the deployment only after a tested fallback can boot without them. Keep unrelated vault, session and webhook keys unchanged. Restart and repeat the ownership, access and delivery checks.

**Complete** — Both existing agents are managed from one human account without password fallback or runtime name-based privileges. Old cookies and mailbox passwords cannot administer or authorize a client. Original valid grants still work within their original lifetime and scopes. New connections follow the same management path. Record any explicit exception and its evidence.

## When a client requires new authorization

If a grant is missing, expired or compromised, diagnose that grant separately. Never ask for a provider password, copy tokens or extend expiry. For a functioning connection, stage a replacement only with explicit owner consent. Keep the prior authorization valid until the new one has passed identity, scope, refresh and delivery checks where the provider allows overlap. Recreate and verify grant-bound callbacks for the new grant. Fence duplicate delivery during handover, retain polling and revoke only the superseded grant. If overlap is impossible, agree on a reconnect window and record the interruption. Revoke a compromised grant immediately. Report any forced reconnect as an exception.

## Rehearsal and rollback

Use [the pinned local checks](development.md#edit-and-verify) and `RELAY_PREVIOUS_BIN` plus `RELAY_FALLBACK_BIN` against temporary SQLite copies. Run a fresh install, an upgrade from the actual prior release, a schema-aware fallback with continued writes, re-upgrade and isolated snapshot recovery. Inject interruption, an incompatible schema, concurrent refresh, code exchange, delayed callback and a crash after commit. Verify decryption, replay without duplicate effects, one winner for racing claims, stable event IDs, unchanged expiry, redaction, audit privacy and foreign keys.

| Failure point | Safe response |
| --- | --- |
| Before a migration commits | Roll back the transaction. Verify the prior binary on the unchanged schema. |
| After expansion, before owner switch | Keep the original controls available. Use the tested schema-aware fallback, halt new setup and preserve claims and grants. |
| After passkey-only mode | Use a compatible build that honors the durable mode, recovery, restrictions and revocations. Disable affected mutations or fail closed and fix forward. Never restore password access by toggling a flag or booting an older image. |
| Volume incident | Preserve the newer volume. Isolate a restored copy with outbound traffic disabled. Reconcile later writes, credential changes, code consumption, revocations, jobs and external effects. Obtain approval before destructive recovery. |

Rook refuses unfamiliar migration history. Never edit the ledger to run an older image. Keep backup recovery independent of access to live agent accounts. Run two cleanup and review passes before release, first on identity and permission checks, then on compatibility, tests and operating instructions.
