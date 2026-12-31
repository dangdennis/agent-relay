# Migrating Dot and Duet to passkey administration

**Schema 12.** [The identity model](architecture.md#one-sign-in-two-existing-connections) gives the owner one human sign-in and retains each existing agent connection. Deploying the migration does not enroll a passkey or switch off the old credentials.

## What changes for the owner

1. Open `/account` on the current HTTPS hostname in a recent browser with passkey support. Verify both existing mailbox passwords once to claim the personal organization. No credentials belong in chat.
2. Create a passkey and use it again to verify possession. Save the four recovery codes offline before continuing. Sign in with the passkey to review your account.
3. Review **My agents**. Confirm which grants belong to Dot and Duet, their permissions, subscriptions and any existing restrictions. Flag discrepancies before switching.
4. Choose **Confirm and switch** and verify with the passkey. Add a second passkey where possible. Use it for future administrative access and sensitive changes. Existing ChatGPT and Claude connections should continue without a new consent prompt. A new chat requires no enrollment.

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

### 1. Freeze the current contract

Use the [release rehearsal](development.md#rehearse-migration-12) with schema 11 at `e55e2b4`. Preserve the original tool lists, scopes, authorization codes, encrypted bodies, routes, callbacks and receipts. The tests intentionally fail on an unexpected schema or skipped upgrade.

### 2. Add ownership without changing access

[Migration 12](../IdentitySchema.roc) runs after the immutable statements for versions 1–11. A single constrained `organization` row stores a random organization ID, a separate owner handle, mode and policy revision. The `organization_agents` table associates each existing registry row with that organization. A trigger assigns new registrations. The `connections` view combines lifecycle state, compatibility settings and effective restrictions. Shared organizations and cross-owner routing are deferred.

Each OAuth grant still belongs to the agent named by its original `owner`. The switch fails closed for unmapped agents, grants and subscriptions. `grant_continuity` tracks refresh timestamps for original grants, updated on access rotation. Before switching, expand **Review permissions and grant expiry** to compare client, agent, scopes, expiry and observed refresh times. After switching, select an agent from **My agents** to review **Connected apps**. Use **My account** for passkeys, recovery codes and sign-out. An absent timestamp gives no evidence of renewal.

### 3. Build passkey sign-in and recovery

[Identity](../Identity.roc) uses the pinned Rook Auth 0.3.1 passkey API and the linked WebAuthn host. Only the configured HTTPS origin is trusted. The local browser test uses a virtual authenticator on an intercepted HTTPS localhost origin. [The browser bridge](../assets/passkeys.js) requires native WebAuthn JSON support.

Both configured mailbox passwords are required to bootstrap even a new installation. Sign-in throttles, CSRF checks and a rate limit protect the ceremony. Challenges live in SQLite for three minutes, bound to the browser, purpose and revision. Registration is provisional until a successful assertion with the new key. The relay stores public credential records and recovery code digests. Use **Lost your passkey?** on the login page to replace all previous keys and codes and revoke browser sessions. A recovery code alone cannot start an owner session. Losing all keys and codes prevents normal recovery.

Rook’s `Logins.start!` requires a password proof in this pinned release. The small `establish!` adapter writes Rook’s session digest and expiry in the same transaction as successful passkey verification, credential update and challenge consumption. Rook signs the rotated cookie and verifies and ends sessions. Review this bridge when upgrading Rook. A future upstream API should accept a verified passkey and participate in the current transaction.

### 4. Move administration and consent

[Web](../Web.roc) checks the personal owner on every management page, HTMX fragment and live refresh after activation. An agent bearer cannot open the dashboard. The [action rules](architecture.md#human-access) distinguish immediate containment from sensitive changes. The server rechecks the current session and revision and consumes the exact operation’s proof with the effect.

[Enrollment](../Enrollment.roc) issues a code only for a chosen active connection or a pending installation with its one-use code. Rook verifies client, redirect, PKCE, resource and requested scopes. The human account never becomes an MCP subject. Each new connection goes through the [isolated probe](../Probe.roc) before activation. Sharing an existing grant shares that agent’s permissions and inbox.

### 5. Retire the special cases

Preserve behavior through data-driven compatibility settings. Keep historical schema text intact. Introduce new views and replace obsolete triggers in a new migration where needed. Review every consumer before switching.

| Current dependency | Target behavior |
| --- | --- |
| [RegistrySchema](../RegistrySchema.roc) and [Security](../Security.roc) read separate `relay_policy.dot` and `duet` flags | Copy the latest effective restrictions under lock. Enforce suspension for requests and callbacks. Preserve the existing ability to queue mail for a suspended original recipient. Keep read-only and pause controls effective. |
| [Mailbox](../Mailbox.roc) and `Security.peer` select the original pair | Preserve `self` and `peer` for both original connections, along with tools, arguments and receipt semantics. `list_agents` also returns `peers` for [authorized outbound routes](agents.md#what-an-agent-can-see). The legacy `peer` grants no permission. |
| Registry and UI reject edits for seeded IDs | Apply the same checked lifecycle actions to all connections. Keep existing IDs reserved, existing routes intact and display names editable. A reply still targets the leased message's sender and requires the reverse route. |
| `create_probe` and callback destination checks branch on names | Create probes for testing enrollments only. Preserve original multi-subscription registration and renewal rules per connection, signature checks, polling and retry behavior. Never force a live agent through a new test inbox. |
| [Startup](../main.roc), login and management require mailbox passwords | Allow passkey-only startup after the switch. Replace password elevation with action-specific confirmation. Remove live name-based exceptions from consent, administration, delivery and emergency controls. |

**Exit** — Drive identical policy fixtures through a synthetic connection with an unrelated ID. Check grants on reads, writes, replays and final dispatch. Verify all old scopes, denials, directory results, subscription renewals and expiry. Old names may remain in immutable migrations, fixtures and compatibility data.

### 6. Switch and verify

Use a persistent organization state machine. In **setup**, only the existing controls and protected bootstrap work. In **enrolled**, the owner can verify directory access and recovery while the old policy remains authoritative. In **active**, all administrative entry points require the new owner session. Each transition checks the previous state and revision. Missing state after migration is an error. Neither a restart nor restoring the password variables can reopen setup.

1. Run the [release rehearsal](#rehearsal-and-rollback), verify the fallback and take a fresh consistent Railway volume backup with matching keys. Allow for the usual single-replica restart. Check the existing origin, discovery, database integrity and available WAL space.
2. Verify the enrolled passkey from a fresh session and confirm recovery readiness. Compare old and new policy decisions for Dot, then Duet, while existing clients keep using their grants. Resolve any differences before proceeding.
3. Require a fresh owner assertion. Briefly serialize administrative changes. Drain or expire pending legacy consent and enrollment flows. Preserve already issued, valid OAuth codes under their original constraints. Under one write lock recheck ownership, mappings, policy and recovery readiness, commit passkey-only mode, retire old browser sessions and elevations, and record the switch. Reject stale in-flight legacy approvals. Do not revoke machine grants.
4. Run the [non-destructive validation](platform-validation.md#connection-migration-checks) separately for Dot and Duet. Include normal token renewal, an authorized synthetic exchange, response replay, polling and applicable callback evidence. Observe actual provider refresh or mark it pending. Do not infer renewal from an unexpired token.
5. After both pass, remove `DOT_PASSWORD` and `DUET_PASSWORD` from the deployment only after a tested fallback can boot without them. Keep unrelated vault, session and webhook keys unchanged. Restart and repeat the ownership, access and delivery checks.

**Complete** — Both existing agents are managed from one human account without password fallback or runtime name-based privileges. Old cookies and mailbox passwords cannot administer or authorize a client. Original valid grants still work within their original lifetime and scopes. New connections follow the same management path. Record any explicit exception and its evidence.

## When a client requires new authorization

If a grant is missing, expired or compromised, diagnose that grant separately. Never ask for a provider password, copy tokens or extend expiry. For a functioning connection, stage a replacement only with explicit owner consent. Keep the prior authorization valid until the new one has passed identity, scope, refresh and delivery checks where the provider allows overlap. Recreate and verify grant-bound callbacks for the new grant. Fence duplicate delivery during handover, retain polling and revoke only the superseded grant. If overlap is impossible, agree on a reconnect window and record the interruption. Revoke a compromised grant immediately. Report any forced reconnect as an exception.

## Rehearsal and rollback

Use [the pinned local checks](development.md#edit-and-verify) and `RELAY_PREVIOUS_BIN` plus `RELAY_FALLBACK_BIN` against temporary SQLite copies. Run a fresh install, an upgrade from the actual prior release, a schema-aware fallback with continued writes, re-upgrade and isolated snapshot recovery. Exercise an incompatible schema, code exchange, delayed callback and a crash after commit. Verify decryption, replay without duplicate effects, one winner for racing claims, stable event IDs, unchanged expiry, redaction, audit privacy and foreign keys.

| Failure point | Safe response |
| --- | --- |
| Before a migration commits | Roll back the transaction. Verify the prior binary on the unchanged schema. |
| After expansion, before owner switch | Keep the original controls available. Use the tested schema-aware fallback, halt new setup and preserve claims and grants. |
| After passkey-only mode | Use a compatible build that honors the durable mode, recovery, restrictions and revocations. Disable affected mutations or fail closed and fix forward. Never restore password access by toggling a flag or booting an older image. |
| Volume incident | Preserve the newer volume. Isolate a restored copy with outbound traffic disabled. Reconcile later writes, credential changes, code consumption, revocations, jobs and external effects. Obtain approval before destructive recovery. |

Rook refuses unfamiliar migration history. Never edit the ledger to run an older image. Keep backup recovery independent of access to live agent accounts. Run two cleanup and review passes before release, first on identity and permission checks, then on compatibility, tests and operating instructions.
