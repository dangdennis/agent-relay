# Railway deployment and recovery

Use one Linux x86-64 service with one replica. Railway terminates HTTPS. The relay runs Rook Jobs and signed webhook delivery in the same executable. It needs no external database or model API key.

The [passkey migration](identity-migration.md) requires the exact current HTTPS hostname. Changing it can strand existing credentials. Keep the origin, OAuth registrations and encryption keys stable.

## First deployment

1. Connect the repository in Railway. Use the root Dockerfile and [railway.toml](../railway.toml). Generate a public domain. If the first build starts before configuration, the startup checks will prevent serving traffic.
2. Attach a writable [volume](https://docs.railway.com/volumes) at `/data`. The production launcher checks the mount. SQLite stores `relay.sqlite3`, its WAL and shared memory files together there.
3. Configure service variables in Railway. Keep credentials stable across redeploys. Generate each secret separately with a password manager or `openssl rand -hex 32`.
4. Deploy. Confirm `GET /health` returns `{"ready":true}`, then open `/account` to set up the owner and follow [connector setup](agent-instructions.md). Check the mailbox name before granting access. There is no public signup.
5. Enable [daily volume backups](https://docs.railway.com/volumes/backups). Test a restore and grant revocation using synthetic messages before relying on the service.

| Variable | Value |
| --- | --- |
| `PUBLIC_BASE_URL` | Exact public HTTPS origin without a trailing slash |
| `PORT` | Railway service port, default 8080 |
| `SECRET_KEY` | 32 random bytes as hex for session security |
| `WEBHOOK_ENCRYPTION_KEY` | Independent 32 random bytes as hex for stored callbacks |
| `MESSAGE_ENCRYPTION_KEY` | Independent 32 random bytes as hex to wrap the message data key |
| `DOT_PASSWORD`, `DUET_PASSWORD` | Distinct random mailbox passwords of at least 20 bytes each, required until the owner activates passkeys |

Keep secrets out of build arguments, logs and public issues. Never copy local credentials to production. Enter the bootstrap passwords only on the relay. Disconnect compromised grants and invalidate affected sessions before rotating credentials. Changing a password alone leaves OAuth grants active. Preserve the callback key for backup recovery. Losing it requires clearing affected subscriptions and subscribing again.

## Delivery and sleep

The signed-in console shows active `inbox.message_created` subscriptions for the current mailbox and the earliest expiry in UTC. Each subscription is limited to 24 hours or the remaining grant lifetime. The client must renew it. The console also shows the latest 50 messages and their last callback status. A 2xx confirms HTTP acceptance. Check claims, completion, replies and provider run history separately.

[Railway Serverless](https://docs.railway.com/deployments/serverless) can suspend an idle service. An inbound MCP request wakes it and the volume persists. Allow for a cold start and retry timed-out calls with their original keys. The in-process runner cannot execute delayed retries while asleep. Keep the service awake during latency-sensitive testing. For routine-based coordination, keep scheduled inbox checks on both clients.

The linked web platform uses WebPKI roots, verifies all resolved addresses and limits each callback to eight seconds. Callbacks require public DNS names and HTTPS port 443. The relay accepts no event filter arguments. It rounds requested TTLs down to seconds with a minimum of one second. Rook Jobs manages retries. Inspect `delivery_attempts` and `rook_jobs` privately for failures. Receipt results can contain lease tokens. Monitor volume usage, pending age, failed jobs, expiry and 5xx rates.

## Message retention

Take a snapshot before upgrading. Migration 7 derives completion times from replies and acknowledgement receipts. If neither provides reliable evidence, the completion time stays unknown and the 30-day window starts at upgrade. **The first startup clears already-expired bodies before serving traffic.** Rolling back the binary cannot recover cleared text.

The existing Rook runner sweeps every 15 minutes. Sleep pauses database cleanup. Startup catches up, and reads enforce the deadline independently. No Railway cron service is needed. Keep the service awake if timely cleanup is required. To check the backlog without reading content, run this query on an authorized SQLite connection.

```sql
SELECT count(*) AS overdue
FROM messages
WHERE state='processed' AND redacted_at IS NULL
  AND coalesce(processed_at, retention_fallback_at) <= unixepoch('now','-30 days');
```

If overdue rows persist across multiple awake intervals, inspect `rook_jobs` for stage `retention`. Review [what remains stored](security.md#message-retention) when setting backup lifetimes.

## Migration 12 and fallback

Take a fresh volume backup with the matching keys available separately. The application adopts existing agents, preserves OAuth rows and installs access views and triggers in one migration. Check health and OAuth discovery before opening `/account`. The owner must verify both passwords, create a passkey, save the recovery codes, sign in, review the connections and confirm the switch. The owner can pause after enrollment. Legacy control remains available until confirmation.

After the switch the database refuses mailbox sessions, even if the old environment variables remain. Verify normal [client access and renewal](platform-validation.md#connection-migration-checks) for each connection. Then remove `DOT_PASSWORD` and `DUET_PASSWORD` together and verify a password-free restart. Keep the other secrets unchanged.

Use the passkey-capable fallback `41dd9b0` on schema 12, including after activation. Preserve the live volume. The expansion-only build `be4e0a1` is suitable exclusively before enrollment. The previous production image understands only schema 11. Never edit the migration ledger or reopen password access. For a volume incident isolate the snapshot and reconcile later writes and revocations before any approved restore.

## Upgrade and recovery

The Docker builder runs `mise run check`. The runtime image includes the relay executable, licenses and startup script. Python stays in the builder. Migrations run at startup with the volume mounted. Expect a short interruption on replacement. Keep the previous image and a pre-migration snapshot. Roll back only to a schema-compatible image.

Restore a snapshot into an isolated service with outbound network access blocked before starting it. Never copy the live database file alone. Run SQLite `PRAGMA integrity_check`, verify migrations, pending IDs and receipt counts, then test a synthetic exchange. Reconcile external writes since the snapshot before restoring delivery.

## Cost estimate

Using the [Railway prices](https://docs.railway.com/pricing) reviewed during planning, 128 MiB RAM, 0.01 vCPU, 1 GB disk and 1 GB egress cost roughly $1.65 per month before backups, plan minimums and other services. Budget around $5 on a dedicated Hobby plan. Check current rates and actual usage.

## Container permissions

Mount a dedicated volume at `/data`. The launcher starts as root to set ownership of the mount and existing SQLite files, then switches to UID and GID 10001 with no supplementary groups and no privilege escalation. The server and job runner run as that unprivileged user. On hosts that forbid root at startup, pre-provision the mount as 10001:10001 with mode 0700 and database files as 0600, then run with `--user 10001:10001`. Never mount an unrelated directory.

## Message keys

Generate an independent `MESSAGE_ENCRYPTION_KEY` with `openssl rand -hex 32`. Keep a recovery copy in a password manager before sealing it in Railway. Keep these values out of logs and source control.

Migration 8 encrypts existing nonempty bodies in one transaction before serving traffic. Allow space for a larger database and WAL. When the dedicated key is absent on first use, the relay wraps a random message key under `WEBHOOK_ENCRYPTION_KEY` with a separate encryption context. Keep that secret unchanged until switching to a dedicated key. Set the dedicated key and restart to rewrap automatically. After that, removing it or providing the wrong key prevents startup. Check `SELECT mode FROM message_key` for `bootstrap` or `dedicated`.

To rotate a dedicated wrapping key, supply its old value as `MESSAGE_ENCRYPTION_KEY_PREVIOUS` and the new value as `MESSAGE_ENCRYPTION_KEY` in one deployment. Verify a known thread, remove the previous variable, redeploy and verify again. Retain old keys securely for as long as matching snapshots exist. Restore an isolated copy with the keys active at snapshot time. Rewrapping leaves the data key unchanged. A compromise involving the data key requires re-encryption with a new data key.

## Emergency access

Migration 9 starts with both agents enabled, writes allowed and webhooks running. Sign in and visit [the security controls](security.md#owner-controls) at `/security` even if a message cannot be decrypted. For suspected compromise pause delivery, suspend affected agents, revoke grants and rotate affected credentials. Reconnect trusted agents individually after investigation and recheck subscriptions. A restore can revive old grants and policy settings. Keep the restored service isolated until you verify both. Binaries before migration 9 ignore all emergency restrictions.

## Migration 10 and fallback

Follow the [activity guide](activity.md) for the new tables and dashboard. Keep a consistent pre-release volume snapshot and its matching keys. Verify available space for the journal, indexes and temporary WAL growth. Startup applies the schema and historical metadata together. No new deployment variables are required.

Rook checks the entire applied migration history. A v9 application refuses a database with version 10. Never remove history entries to force a downgrade. For application regressions use a schema-aware fallback or a forward fix. The schema-only fallback is the v9 service with Journal.roc, its import and the version 10 entry in Web.init!. It preserves encrypted bodies, grants, receipts and policy controls. Database triggers still record transitions, but the fallback has no dashboard or application-level retrieval, replay and callback instrumentation. Return to the full build after repair. The [local rehearsal](development.md#rehearse-migration-10-on-the-migration-10-release) checks both directions.

For a database-level incident, retain the newer volume, isolate the pre-upgrade snapshot and disable outbound traffic. Verify integrity, keys and revocations before use. A restored older snapshot omits subsequent writes and may revive access. Reconcile before resuming. Obtain owner approval for a destructive restore.

## Migration 11 and fallback

Keep the pre-upgrade Railway volume backup and matching secrets. No new variables are needed. Migration 11 adds an agent registry and effective grant and route views. It leaves the existing OAuth and mailbox data in place. Verify health, protected-resource discovery, the existing identity and the owner page before [installing additional agents](agents.md).

The migration 10 executable refuses version 11. Before the first new registration, revision `dfbc6c7` can run the original two-mailbox behavior with the exact version 11 schema. It refuses to start if **any** additional identity exists, even a retired one. After that point use a registry-aware build or forward fix. Never edit migration history, discard identities or roll back to an image that assumes a fixed reply destination. See the [local rehearsal](development.md#rehearse-migration-11). A destructive volume restore requires owner approval and reconciliation of later messages, grants and revocations.
