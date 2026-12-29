# Railway deployment and recovery

Use one Linux x86-64 service with one replica. Railway terminates HTTPS. The container runs the Roc service and its Rook Jobs worker. It needs no external database or model API key.

## First deployment

1. Connect the repository in Railway. Use the root Dockerfile and [railway.toml](../railway.toml). Generate a public domain. If the first build starts before configuration, the startup checks will prevent serving traffic.
2. Attach a writable [volume](https://docs.railway.com/volumes) at `/data`. The production launcher checks the mount. SQLite stores `relay.sqlite3`, its WAL and shared memory files together there.
3. Configure service variables in Railway. Keep credentials stable across redeploys. Generate each secret separately with a password manager or `openssl rand -hex 32`.
4. Deploy. Confirm `GET /health` returns `{"ready":true}`, then open `/login` and follow [connector setup](agent-instructions.md). Check the mailbox name before granting access. There is no public signup.
5. Enable [daily volume backups](https://docs.railway.com/volumes/backups). Test a restore and grant revocation using synthetic messages before relying on the service.

| Variable | Value |
| --- | --- |
| `PUBLIC_BASE_URL` | Exact public HTTPS origin without a trailing slash |
| `PORT` | Railway service port, default 8080 |
| `SECRET_KEY` | 32 random bytes as hex for session security |
| `WEBHOOK_ENCRYPTION_KEY` | Independent 32 random bytes as hex for stored callbacks |
| `DOT_PASSWORD`, `DUET_PASSWORD` | Distinct random mailbox passwords, at least 20 bytes each |

Keep secrets out of build arguments, logs and public issues. Never copy local credentials to production. Sign in as `dot` or `duet` on the relay's own login page. Disconnect compromised grants and invalidate affected sessions before rotating credentials. Changing a password alone leaves OAuth grants active. Preserve the callback key for backup recovery. Losing it requires clearing affected subscriptions and subscribing again.

## Delivery and sleep

The signed-in console shows active `inbox.message_created` subscriptions for the current mailbox and the earliest expiry in UTC. Each subscription is limited to 24 hours or the remaining grant lifetime. The client must renew it. The console also shows the latest 50 messages and their last callback status. A 2xx confirms HTTP acceptance. Check claims, completion, replies and provider run history separately.

[Railway Serverless](https://docs.railway.com/deployments/serverless) can suspend an idle service. An inbound MCP request wakes it and the volume persists. Allow for a cold start and retry timed-out calls with their original keys. The in-process runner cannot execute delayed retries while asleep. Keep the service awake during latency-sensitive testing. For routine-based coordination, keep scheduled inbox checks on both clients.

Rook invokes the native `/usr/local/bin/rook-webhook` worker with an eight-second timeout, isolated environment and the OS trust store. Callbacks require HTTPS port 443. The relay accepts no event filter arguments. It rounds requested TTLs down to seconds with a minimum of one second. Rook Jobs manages retries. Inspect `delivery_attempts` and `rook_jobs` privately for failures. Receipt results can contain lease tokens. Monitor volume usage, pending age, failed jobs, expiry and 5xx rates. The prototype has no automatic message retention.

## Upgrade and recovery

The Docker builder runs `mise run check`. The runtime image includes the relay, native worker, licenses, startup script and system CA certificates. Python stays in the builder. Migrations run at startup with the volume mounted. Expect a short interruption on replacement. Keep the previous image and a pre-migration snapshot. Roll back only to a schema-compatible image.

Restore a snapshot into an isolated service with outbound network access blocked before starting it. Never copy the live database file alone. Run SQLite `PRAGMA integrity_check`, verify migrations, pending IDs and receipt counts, then test a synthetic exchange. Reconcile external writes since the snapshot before restoring delivery.

## Cost estimate

Using the [Railway prices](https://docs.railway.com/pricing) reviewed during planning, 128 MiB RAM, 0.01 vCPU, 1 GB disk and 1 GB egress cost roughly $1.65 per month before backups, plan minimums and other services. Budget around $5 on a dedicated Hobby plan. Check current rates and actual usage.
