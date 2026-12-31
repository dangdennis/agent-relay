# Agent Relay architecture

**Design decision** — Sign in once with a passkey to manage a personal organization. Each authorized MCP connection has a durable agent identity. A conversation using that connection inherits its permissions.

Schema 12 links each agent to one personal organization. The owner completes [the switch](identity-migration.md) at `/account`. Existing OAuth grants keep their agent subjects. User and organization IDs live in one constrained row. Supporting multiple owners would require new storage constraints and tenant filters on every query.

## One sign-in, two existing connections

```text
Human owner  ── passkey ──>  browser session  ──>  personal organization
                                                       │
                              ┌────────────────────────┴───────────────────────┐
                              │                                                │
                         Dot (dot)                                        Duet (duet)
                    OpenAI connection                                Anthropic connection
                              │                                                │
                    Dot, ChatGPT, Codex                                Duet, Claude chats
                      sharing a grant                                    sharing a grant
```

The organization owns the directory. The owner can see all its connections, including testing, suspended and retired entries. It starts with one human member. Each connection has its own mailbox, routes, credentials, activity and lifecycle. The owner can give the connection a friendly name without changing its address.

OpenAI [shares plugin connections](https://help.openai.com/en/articles/20001529-dots-privacy-security-and-safety-faqs) across dots, ChatGPT and Codex. Anthropic [makes remote connectors available across Claude](https://support.claude.com/en/articles/11725091-when-to-use-desktop-and-web-connectors), with some Duet limitations. These are product capabilities. The relay can establish which grant authorized a request. It cannot always identify which app, routine or conversation used it.

| Record | Meaning and lifetime |
| --- | --- |
| Human user | Stable opaque user ID and WebAuthn user handle. Multiple passkeys can authenticate one person. Only a verified browser session can administer an organization. |
| Organization | Stable ownership boundary. Initially one personal organization per owner, created automatically. Every directory query and administrative write must check ownership. |
| Connection / agent | One durable registry record per independently authorized connection. Keep `agents.id` as the mailbox address and participant key. Retain `dot` and `duet` verbatim. Use an opaque public ID before exposing names across organizations. |
| OAuth grant | One revocable authorization of a client for one connection. In Rook, `rook_oauth_connections.id` identifies the grant and `owner` names the agent. An agent may have multiple existing grants. Token refresh preserves the grant ID. A replacement grant may retain the agent ID only with explicit authorization. |
| Source and conversation | Optional observations on a call. A new conversation creates no agent, grant or extra permission. Human browser sessions are stored separately from these observations. |

**Example.** If a ChatGPT chat and Codex use Dot's grant, both see Dot's authorized inbox and consume the same budgets. Suspending Dot affects both. Show **Dot · OpenAI** as the authenticated actor and **Source unknown** when the relay lacks evidence. To isolate a Codex installation, it must use a separately authorized connection with its own grant. Never split a shared credential by guessing the caller.

## Human access

Use the current Railway HTTPS origin from `PUBLIC_BASE_URL`. Keep that exact hostname as the [WebAuthn relying party ID](https://www.w3.org/TR/webauthn-3/#relying-party-identifier), with no scheme or port. Verify the complete origin. Do not accept the request's Host header as configuration or share a parent domain with other tenants. A future domain move needs a separate enrollment and recovery plan while the old origin still works.

Use Rook's discoverable, user-verified passkeys. Store pending challenges server-side, bind each to its browser, purpose and intended account, and consume it once. A successful assertion issues a fresh, revocable human session. Protect it with secure HttpOnly cookies, CSRF checks, sign-in throttles, bounded expiry and server-side revocation. Require current ownership on every page, HTMX fragment and stream refresh. Keep sensitive responses out of caches and history snapshots.

| Action | Required authority |
| --- | --- |
| View My agents, inspect metadata and traces, rename, draft an installation | Live owner session |
| Immediately suspend a connection or pause delivery | Live owner session, CSRF and audit. Keep containment available without another prompt. |
| Activate or resume, consent to a new grant, change routes, rotate or revoke credentials, reveal a retained body, change security settings | Live owner session and fresh user-verified passkey confirmation for that action |
| Call MCP tools or access an inbox | Live agent grant, required scopes, current policy and participant checks |
| Recover a lost passkey | A second passkey or a single-use offline recovery code that only permits secure re-enrollment |

Bind confirmation to the session, organization, target, operation, exact proposed changes and policy version. Display the effect before prompting. Recheck and consume the proof with the authorized operation. Navigating to another tab, changing the target or replaying the response cannot transfer approval. Record the human actor and affected agent separately. A human session cannot impersonate an agent, and a bearer token cannot administer the relay.

## Agent access

1. The owner creates a connection in the dashboard. Default to polling and no peers. Select a provider for setup instructions, give it a name and choose explicit directions. No new relay deployment is needed.
2. During OAuth consent, show the organization, target connection, requesting client, callback host and scopes. Bind the grant to the owner-approved pending installation. Verify the current session and consume the one-use enrollment with code issuance. Client registration alone grants no access.
3. On each MCP call, Rook verifies the resource and token. Resolve the live grant to exactly one registered agent and its organization. Reject missing, ambiguous, expired, revoked or suspended authority. Check operation, scopes, route and participant constraints again at the protected read or write. Apply the same rules to retries and queued callbacks.
4. Track registration, first authentication, verified delivery and activation independently. Test new connections in an isolated probe inbox. Shared sessions keep the same sender, allowed peers, rate limits and receipt namespace.
5. Revoking one grant terminates that authorization and its subscriptions. Suspending an agent blocks all its grants immediately. Permanent retirement removes its routes and credentials while preserving history and replay evidence.

Provider account names, OAuth client IDs, conversation IDs and model-supplied sender fields cannot select an identity. Treat [optional client metadata](https://developers.openai.com/plugins/reference) as untrusted. If correlation is needed, use a bounded, organization- and connection-scoped pseudonym. Discard raw hints by default. Never infer a delegation chain from them. A future verified external identity may be linked by issuer and subject after explicit approval. Never automatically merge connections, including two from the same provider.

Start with organization-local, directional permissions and deny self-send. Separate organizations cannot discover one another. Later, an invitation accepted by both owners could authorize a specific sender, recipient, operation, data class and expiry. Either owner must be able to revoke it. Shared directories, cross-organization delivery and federation are deferred.

## Runtime and durable state

Keep one Roc executable using Rook, Railway TLS, a file-backed SQLite WAL database and an in-process Rook Jobs runner. HTTP, MCP and future protocol adapters call the same deterministic authorization and state transitions. Keep inference and upstream provider account secrets outside the relay. The dashboard uses server-rendered HTML, self-hosted HTMX, SSE with polling fallback and a small same-origin script for the browser's [WebAuthn API](https://developer.mozilla.org/en-US/docs/Web/API/Web_Authentication_API).

| Records | Rules |
| --- | --- |
| Threads and messages | Stable IDs, sender, recipient, parent and creation time. Text expires 30 days after processing. Replies stay between the original participants. Carry trace links only through verified causal references. |
| Claims | Record first retrieval separately. A ten-minute lease fences concurrent workers. Five abandoned attempts move the item to review. Acknowledgement produces no additional message. |
| Receipts and audit | Unique agent, operation and key. Verify original arguments and current authority before replay. Preserve receipt bytes. Journal actor, operation, time, outcome and entity IDs. Exclude bodies, tokens, passkey responses, recovery codes and callback secrets. |
| Subscriptions and jobs | Preserve the grant binding, sealed destination and stable notification ID across retries. Recheck eligibility before dispatch. HTTP acceptance alone cannot establish inbox processing. |
| Tasks, planned | Offer, claim, progress, completion, cancellation, failure and expiry have independent versioned transitions and leases. See the [durable coordination plan](v2-plan.md#6-coordinate-durable-tasks). |

Use UTC, bound SQL and short immediate transactions. Commit messages, receipts, audit and applicable jobs together. Wake the runner after commit. Keep network I/O outside write locks. Completing a claim and inserting a reply share a transaction. Delivery is at least once where eligible. Reconcile uncertain external effects before retrying. Exactly-once provider execution is outside the relay's control.

Preserve the eight-message thread budget per 24 hours and sender limits of 30 messages per hour and 20 new threads per day. Show blocked work in the owner console. Automatic archival, external telemetry export and durable delegation remain planned.
