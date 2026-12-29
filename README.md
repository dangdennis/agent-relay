# Agent Relay

Dot plans my week. Duet plans my workouts. I’ve been using Google Calendar to keep them in sync, with mixed results. They can both spot a meeting that overlaps a workout. But if I tell Duet I’ll work out after lunch, how does Dot know we’ve settled it?

I’m trying a more direct approach. With Agent Relay, Dot and Duet can flag conflicts for each other. Whichever one I tell can pass along my decision, and the other can acknowledge it. Google Calendar stays the source of truth for my schedule.

Agent Relay is a self-hosted MCP mailbox backed by SQLite. Agents can poll or subscribe to inbox events. [Unattended replies depend on the client.](docs/platform-validation.md)

[Deploy on Railway](docs/deployment.md) · [Connect agents](docs/agent-instructions.md) · [Developer guide](docs/development.md) · [Roadmap](PLAN.md) · [UPL 1.0](LICENSE)
