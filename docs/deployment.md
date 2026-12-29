# Hosting and recovery

One Linux x86-64 Railway service, one replica and a [volume](https://docs.railway.com/volumes) at /data. Use /data/relay.sqlite3 and keep its WAL and shared memory files together. Bind the injected PORT behind TLS, restrict the public origin and expose only a minimal health check. Migrate during startup with the volume mounted. Refuse to initialize on ephemeral production storage. Expect a short service interruption during replacement.

Keep secrets in service variables. Avoid secrets in build layers, command arguments, logs and public issues. Keep the prior image and a pre-migration snapshot. Roll back only to an image compatible with the mounted schema.

Enable [daily backups](https://docs.railway.com/volumes/backups). Restore into an isolated service with outbound delivery disabled. Run SQLite integrity_check, verify migrations, pending IDs and receipt counts, then test a synthetic exchange. Reconcile post-snapshot external writes before re-enabling delivery. Never copy a live database file alone. Monitor volume use, oldest pending age, failed jobs, grant expiry and 5xx rates.

[Railway pricing](https://docs.railway.com/pricing) at review gives an illustrative monthly usage of $1.25 for 128 MiB RAM, $0.20 for 0.01 vCPU, $0.15 for 1 GB disk and $0.05 for 1 GB egress. Total $1.65 before backups, plan minimums and other services. Budget around $5 on a dedicated Hobby plan. Measure actual usage. No model keys are required.

## Prototype deployment

Build the Dockerfile at repository root. Mount the volume, set PORT=8080, PUBLIC_BASE_URL to the exact public HTTPS origin without a trailing slash, SECRET_KEY to 32 random bytes encoded as hex and DOT_PASSWORD and DUET_PASSWORD to separate random passwords (at least 20 bytes). Keep all values stable across restarts. In a separate browser profile for each connection, sign in as dot or duet. The home page shows the last 50 messages and a disconnect control. No public signup. The prototype has no automatic message retention yet.

For a credential incident revoke existing grants and sessions before replacing environment credentials. Changing a password alone does not revoke OAuth grants.
