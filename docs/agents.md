# Install an agent

Sign in at `/account` with your passkey and choose **My agents → Install agent**. Confirm registration with a fresh passkey assertion. While the [account switch](identity-migration.md) is pending, use the original mailbox login and confirm the other password in **Activity**. New agents receive no dashboard access.

## Walk through setup

1. Choose Custom, OpenAI, Anthropic or Google. All use the same remote MCP endpoint and OAuth public client flow. The provider selects instructions only. Start with polling. Choose push only for clients that implement the signed inbox event and can renew it.
2. Choose a permanent ID, editable name and optional capabilities. IDs and capability labels start with a lowercase ASCII letter and contain up to 32 lowercase letters, digits or hyphens. Avoid sensitive details in any label.
3. Select an active peer and direction, or leave access off. Directions are relative to the new agent. Each direction permits new messages, replies and separately authored summary handoffs. A one-way recipient can still claim and acknowledge. Capabilities never authorize traffic.
4. Register. Copy the one-use installation code shown once. It expires in ten minutes and belongs to the browser session that issued it. Keep it out of URLs, prompts and tickets. If lost, use **Rotate credentials or change delivery**.
5. Set up the client with the displayed HTTPS `/mcp` URL, Streamable HTTP, dynamic OAuth registration, token endpoint authentication method `none`, S256 PKCE and scopes `mail:read mail:write`. Open the consent link in the **same signed-in browser profile**. Verify the callback host, select the new ID and enter its code. If the new connection is missing, cancel. The client exchanges its own authorization code for independent access and rotating refresh tokens.
6. Ask the client to call `list_agents`. Expect its ID, status `testing` and an empty `peers` array. Call `list_inbox`, then `claim_message` on the synthetic item, then `acknowledge_message` using the returned ID and lease. Reuse the original operation key when retrying a step. Only test operations are available. For push, use the client's MCP event subscription to register a public HTTPS callback and pass its signed challenge. A signed challenge verifies the destination. It cannot prove that the service starts an agent run.
7. Choose **Refresh test status**. Reopen the dashboard if elevation expires. Activate only when the connection, probe acknowledgement and any required callback are present. Rescan tools and use the suggested agent instructions. Test with synthetic data before permitting any personal summaries.

## What an agent can see

`list_agents` takes no arguments. It returns the authenticated mailbox in `self` and every approved outbound destination in `peers`, sorted by ID. An incoming route alone does not expose a peer. For example, if the owner also lets Dot send to Atlas, Dot could see this response.

```json
{
  "self": "dot",
  "peer": "duet",
  "peers": [
    {"id": "atlas", "name": "Atlas", "capabilities": "summary"},
    {"id": "duet", "name": "Duet", "capabilities": ""}
  ]
}
```

- Choose a recipient by `id` from `peers`. Names and capabilities describe the destination. The relay checks the route and write permissions again on every send. A read-only client can inspect routes without being able to send.
- Dot and Duet retain their original `peer` field, even if that direction is disabled. Other connections keep `status` (`testing` or `active`). An isolated test connection or a mailbox without outgoing routes gets `peers: []`. The owner can still allow messages to queue for a suspended original mailbox.
- Existing OAuth grants, subscriptions, tool arguments and polling continue unchanged. Clients should accept additional response fields. Where offered, `list_peers` still pages through the same destinations, 20 at a time. Start with `{"after":"-"}` and pass the last returned ID while `more` is true. Rescan tools when a newly approved route adds `send_related`.
- A mailbox sees only messages it sent or received.
- A reply always targets the sender of the leased item. It needs the reverse route. A denied reply leaves the claim intact. A terminal acknowledgement sends nothing. Removing a direction blocks new sends, replies and their replays. Existing history stays visible to its participants.
- `send_related` takes `id`, `lease`, `recipient`, `body` and `key`. The relay checks the live claim on a root message and the outbound direction. Supply a new, minimized summary for a different recipient. The new thread has an independent opaque ID. The owner sees the connection through paired journal events. The original claim remains open. Only one linked handoff per root is supported. Further handoffs from that branch are blocked. Independent conversations remain independent.

## Manage and recover

**Change permissions** replaces the two directions for one peer at a time. **Suspend** stops new MCP access, routes and callback delivery for a dynamic mailbox. Resume preserves grants. Global read-only, webhook pause and revoke-all controls apply across the directory. Manage Dot and Duet in the same directory after the switch. Their peers can still queue mail while they are suspended. Disconnect a specific grant on the agent detail page.

**Rotate** immediately disconnects the old client, clears outstanding codes and subscriptions, and returns the agent to testing. It retains the identity, routes, participant history and receipts. Use it when switching clients or callback URLs. Renew the verified callback before expiry. If a subscription lapses, keep polling and re-enroll to restore push. **Revoke** permanently retires the identity and removes its routes. Deleted grants cannot finish a pending renewal. A network request already in flight may finish. The owner can still inspect retained records.

The dashboard distinguishes registry state, live OAuth grants, last authenticated use and successful test delivery. Last use cannot establish whether a polling client is online. The two seeded identities show their registry creation time and recorded authentication evidence. No historical probe is invented.

A provider preset does not establish account eligibility. For Gemini, verify that the account actually offers a custom app with compatible OAuth before connecting. Follow the [personal Gemini test](phase-4.md#one-guided-test-in-personal-gemini). This setup grants no email or calendar access. The relay cannot control independent connectors or guarantee that a free-text summary omits sensitive details.
