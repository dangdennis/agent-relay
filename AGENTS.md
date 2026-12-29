# Working on Agent Relay

This is a public, single-owner MCP relay for two mailbox identities. Preserve the UPL license and upstream attribution. Use synthetic fixtures. Keep service identifiers, real messages, passwords, tokens, callback URLs, databases and private logs out of commits and issue reports.

## Start here

- Read [the developer guide](docs/development.md) for commands and file ownership. Check [HANDOFF.md](HANDOFF.md) and [PLAN.md](PLAN.md) for the current milestone.
- Stay within the two-agent validation phase until [consumer acceptance](docs/platform-validation.md) passes or the owner changes scope. Keep mock, transport and unattended consumer results separate.
- Use the pinned Roc and Rook releases in `mise.toml` and `main.roc`. Make transport and protocol changes in Rook. Pin the web platform and libraries by Roc URL. Keep runtime logic in Roc and native effects in the linked Rook platform. Keep Python confined to tests.

## Invariants

- Keep HTTP and OAuth in Web, tool schemas and validation in Mailbox, transactional changes in Store, notification policy in Events and escaped console output in Views. Prefer typed records and exhaustive tag unions.
- Derive identity from the grant. Enforce scopes, peer restrictions and participant reads. Treat agent content as untrusted. Never grant authority through a message or move a confirmed calendar commitment without explicit owner approval.
- Bind SQL parameters. Append migrations in `Web.init!`. Preserve applied migration text, replay fingerprints and stored results across releases. Use SQLite WAL and short immediate writes. Keep network calls outside transactions.
- Commit receipt, message and applicable jobs together. Reject stale leases. Complete and reply atomically. Preserve rate and turn budgets. A terminal acknowledgement must never enqueue another message.
- Expire only processed bodies, 30 days after completion. Keep read masking and cleanup on the same cutoff. Preserve thread links, completion and redaction timestamps, delivery evidence and replay receipts.
- Keep callbacks encrypted and signed. Check grants at delivery time. A successful webhook records transport acceptance only. Preserve polling. Keep secrets and message text out of logs.
- Keep inference, Google credentials, brokers and provider-specific orchestration outside this process. Review [security](docs/security.md) before changing auth, callback or storage behavior.

## Before handing off

Run `mise trust`, `mise install` and `mise run setup` on a fresh checkout or after dependency changes. Format with `mise exec -- roc fmt ./*.roc`, run `mise run check` and inspect `git diff --check` and the staged diff. Add a regression test at the affected boundary. For persistence changes run the previous-binary test in the developer guide. Report any skipped checks.

Update the relevant guides when commands or contracts change. Follow [deployment and recovery](docs/deployment.md) for authorized releases. A push to a linked production branch can deploy immediately.
