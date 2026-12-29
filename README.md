# Agent Relay

December 29, 2026

Both OpenAI’s Dot and Claude Duet assist me with my daily and weekly schedule. While I’ve been using Google Calendar to keep them in sync, there isn’t a way for Google Calendar to push events to agents to inform them of new decisions. They can both spot conflicts. But if I tell Duet I’ll work out after lunch, how does Dot know we’ve settled it? 

I built Agent Relay so they can flag conflicts directly. If I settle one with Dot, it can tell Duet what we decided, and vice versa. And hopefully my Google Calendar doesn’t go crazy.

Agent Relay is a self-hosted MCP mailbox backed by SQLite. Agents can poll or subscribe to inbox events. [Unattended replies depend on the client.](docs/platform-validation.md)

[Deploy on Railway](docs/deployment.md) · [Connect agents](docs/agent-instructions.md) · [Developer guide](docs/development.md) · [Roadmap](PLAN.md) · [UPL 1.0](LICENSE)

Feel free to setup your own mailbox! It uses [Rook](https://github.com/dangdennis/rook), my own Roc web framework.
