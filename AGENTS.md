# Engineering guide

Read PLAN.md, HANDOFF.md and docs/platform-validation.md first. This public project is a single-owner mailbox. Keep fixtures synthetic. Never commit account details, secrets, service identifiers, SQLite files or real messages. Preserve UPL and upstream notices.

Use Roc nightly-2026-12-26-fe36e5c and Rook v0.3.0. Keep HTTP, domain transitions and effectful persistence distinct. Prefer typed records, opaque IDs, tag unions, exhaustive matching and bound parameters. Isolate Rook changes for upstream review. Use SQLite WAL, immediate short writes, append-only migrations and Rook Jobs for durable notifications. No network I/O while holding a transaction.

Every mutation checks authority and deduplicates retries. Identity comes from a grant. Scope reads to participants. Reject stale leases. Commit reply and completion together. Separate webhook receipt from processing. Never let receipt events cause loops. Keep agent content untrusted, audit sensitive transitions and redact logs. No inference, browser automation, Google credentials or unapproved calendar changes.

Run roc check, roc test and roc build --opt=dev --output=build/relay with pinned dependencies. Exercise the HTTP boundary and real SQLite, including restart, duplicate delivery and authorization failures. Check git diff --check and inspect staged content for secrets. Document any missing checks. Keep docs and handoff in sync. Avoid new services or storage abstraction without evidence. Never label a simulated consumer test as passed.

Pause expansion after the feasibility prototype until both real accounts pass or an explicit change of scope is made. Use deployment and recovery instructions in docs/deployment.md. Keep production data out until backups and grant revocation have been exercised.
