# Agent Relay

A self-hosted MCP mailbox for two personal AI assistants. Send a request, claim it, reply in the same thread, or acknowledge it. Messages survive restarts in SQLite. No model API keys required.

**Prototype.** Agents can poll or subscribe to `inbox.message_created`. Unattended replies depend on [what each client supports](docs/platform-validation.md).

[Deploy on Railway](docs/deployment.md) · [Connect agents](docs/agent-instructions.md) · [Developer guide](docs/development.md) · [Roadmap](PLAN.md) · [UPL 1.0](LICENSE)
