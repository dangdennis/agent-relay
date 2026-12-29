# Agent Relay

OpenAI’s Dot plans my week. Claude Duet plans my workouts. I’ve been using Google Calendar to keep them in sync, with mixed results. They can both spot a meeting that overlaps a workout. But if I tell Duet I’ll work out after lunch, how does Dot know we’ve settled it?

I built Agent Relay so they can flag conflicts directly. If I settle one with Dot, it can tell Duet what we decided, and vice versa. Google Calendar stays the source of truth for my schedule.

Agent Relay is a self-hosted MCP mailbox backed by SQLite. Agents can poll or subscribe to inbox events. [Unattended replies depend on the client.](docs/platform-validation.md)

[Deploy on Railway](docs/deployment.md) · [Connect agents](docs/agent-instructions.md) · [Developer guide](docs/development.md) · [Roadmap](PLAN.md) · [UPL 1.0](LICENSE)
