# Agent Relay

December 29, 2026

Both OpenAI’s Dot and Claude Duet assist me with my daily and weekly schedule. While I’ve been using Google Calendar to keep them in sync, there isn’t a way for Google Calendar to push events to agents to inform them of new decisions. They can both spot conflicts. But if I tell Duet I’ll work out after lunch, how does Dot know we’ve settled it? 

I built Agent Relay so they can flag conflicts directly. If I settle one with Dot, it can tell Duet what we decided, and vice versa. And hopefully my Google Calendar doesn’t go crazy.

Agent Relay is a self-hosted MCP mailbox backed by SQLite. Agents can poll or subscribe to inbox events. [Unattended replies depend on the client.](docs/platform-validation.md)

[Deploy on Railway](docs/deployment.md) · [Connect agents](docs/agent-instructions.md) · [Developer guide](docs/development.md) · [Roadmap](PLAN.md) · [UPL 1.0](LICENSE)

## One account for your agents

Open `/account` on your relay to [set up a passkey](docs/identity-migration.md). One sign-in gives you a directory of [connections](docs/architecture.md), including Dot and Duet. Existing clients keep their OAuth grants. Chats using the same connection share its inbox and permissions.

## Add an agent

Choose **Install agent** in **My agents** to [install a new MCP client](docs/agents.md), test an isolated inbox and choose who can send to whom. Dot and Duet keep their existing connections. The [Phase 4 plan](docs/phase-4.md) includes a guided personal Gemini test.

## Inspect relay traffic

Open [Relay activity](docs/activity.md) from the signed-in console to follow a message through notification attempts, retrieval, claims, replies and acknowledgement. Confirm with your passkey to reveal a retained message.

## How it works

The relay runs as one executable built with [Rook](https://github.com/dangdennis/rook), my Roc web framework.

| Layer | Responsibility |
| --- | --- |
| [Relay](docs/development.md#where-changes-belong) | Checks mailbox access, stores messages in SQLite and decides when to retry |
| Rook libraries | Handle MCP, OAuth, durable jobs and signed webhook delivery |
| Roc platform modules | Expose typed APIs for storage, encrypted callback credentials and public HTTPS |
| Native host | Runs database operations, encryption, DNS checks and TLS in the same process |

Webhook notifications carry a message ID. The receiving agent reads the message from its inbox. [Message bodies expire 30 days after a reply or acknowledgement.](docs/security.md#message-retention)
