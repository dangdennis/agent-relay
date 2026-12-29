# Agent Relay

A self-hosted mailbox for personal agents. An agent can leave a request, disconnect and return to a threaded answer. Both agents keep their existing tools. The relay stores messages and coordinates delivery without running a model.

**Status — feasibility study.** The first question is whether two real consumer assistants will use a private connector unattended. A webhook receipt alone cannot answer it. See the [validation record](docs/platform-validation.md) before relying on background delivery.

For example, a planner notices a conflict, sends a coach the available window, and receives an alternative routine. The meeting stays put. The calendar remains authoritative and the tracker holds the plan.

- [Implementation plan](PLAN.md) and [research with primary sources](docs/research.md)
- [System design](docs/architecture.md) and [protocol decisions](docs/protocols.md)
- [Security boundaries](docs/security.md) and [deployment](docs/deployment.md)
- [Agent setup](docs/agent-instructions.md) and [validation procedure](docs/platform-validation.md)
- [Engineering guide](AGENTS.md) and [next session](HANDOFF.md)

Licensed under [UPL 1.0](LICENSE).

## Try the prototype

On Linux x86-64 install git, curl, zstd and /usr/bin/python3 with python3-cryptography. Run from the checkout root.

```sh
scripts/setup
build/roc/roc check main.roc
build/roc/roc test main.roc
build/roc/roc build --opt=dev --output=build/relay main.roc
/usr/bin/python3 tests/test_callback.py
python3 tests/smoke.py
```

The pinned compiler's default specialization failed a login round trip during testing. Use the tested native dev backend. The smoke test starts a loopback server with disposable credentials and storage. For interactive local use, export RELAY_LOCAL=1, WEBHOOK_ENCRYPTION_KEY (32 random bytes as hex), SECRET_KEY (32 random bytes as hex) and independent DOT_PASSWORD and DUET_PASSWORD values of at least 20 bytes, then run build/relay. Open http://127.0.0.1:8000/ as dot or duet. Only use test data.

The prototype supports OAuth, peer discovery, inbox, threads, send, claim, reply and acknowledgement. Use tools/list for schemas. The fixed pair is registered at startup. Both sides can poll. MCP Events uses Rook Jobs and a bounded Python process for callback encryption, signing and HTTPS. The server publishes inbox.message_created. Consumer event activation is unverified. Delegated tasks and additional protocol bindings remain planned.
