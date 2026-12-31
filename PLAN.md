# Agent Relay implementation plan

## Schema 12 · Passkeys and connection ownership

**Goal** — One passkey sign-in opens the owner's personal organization. It shows two existing agents, Dot and Duet, plus any other registered connections. A new chat using the same OAuth authorization shares that connection's mailbox and permissions.

Start with the [architecture](docs/architecture.md), follow the [migration procedure](docs/identity-migration.md) and record [evidence for each client](docs/platform-validation.md#connection-migration-checks). Code and synthetic checks cover the transition from schema 11. Activation requires the owner’s passkey. Verify both original clients and their renewals separately before removing deployment secrets.

| Order | Deliverable | Acceptance check |
| --- | --- | --- |
| 1 | Freeze the released MCP, OAuth, storage and notification contracts | Run the actual previous executable against synthetic Dot, Duet and a third connection. Capture scopes, responses, denials, encrypted messages, receipts and live subscriptions. |
| 2 | Add organization ownership and connection policy | Account for every existing agent and grant without replacing any. Compare old and new access decisions. Rehearse rollback. |
| 3 | Enable passkey sign-in on the current Railway hostname | Claim once using both mailbox credentials. Verify a new session, a second credential or recovery path, one-use confirmation and rejection of revoked sessions. |
| 4 | Move management and consent to the human owner | Scope the dashboard, HTMX, streams and mutations to the organization. Issue OAuth credentials only for an approved agent. Enforce the single owner and isolate connections. |
| 5 | Replace name-based behavior with stored policy | Keep existing peers, tool shapes, suspension semantics, polling and signed callbacks. Prove the same rules work on arbitrary IDs. |
| 6 | Switch once, then retire mailbox passwords | Verify both existing authorizations after restart and renewal. Exercise the passkey-only fallback. Remove the old sign-in paths and deployment variables. |

**Release condition** — No routine client reconfiguration, mass revocation, permission expansion or rewritten history. If an individual authorization has expired or needs consent, document it and verify that client's recovery separately. Leave it pending until confirmed. Keep unattended provider execution as a separate acceptance question.

Use the [v2 roadmap](docs/v2-plan.md) for later policy, interoperability and task work. Multiple connections from one provider are supported by the design. Shared organizations and communication between different owners remain future work.

## Original rollout and feasibility

The [initial repository review](docs/v2-review.md) and milestones below describe the original two-agent rollout. Preserve the calendar as the scheduling authority and the spreadsheet as the structured tracker. Keep scheduling, planning, inference and Google credentials outside this process.

[Research and evidence](docs/research.md) distinguish published features from hypotheses. An eligible Dot can subscribe to a signed event. Duet can run a routine. Whether both will call this particular server and write replies unattended remains the release gate. Hours of latency until the next scheduled run are acceptable. Flag expired requests instead of acting on stale instructions. If a provider requires per-message approval, record that limitation and pause feature expansion. Do not purchase model usage or replace a consumer agent to make the test pass.

Use one Roc/Rook process, SQLite WAL on a persistent volume and in-process Rook Jobs. The owner operates the service on Railway or another Linux host. A single writer and brief deploy interruptions are acceptable. Revisit Postgres only for measured contention, replicas or failover. [Architecture](docs/architecture.md) defines the target records, states and guarantees. [Protocol decisions](docs/protocols.md) cover MCP, optional standards and interoperability.

### Original milestones and exit tests

| Phase | Change | Evidence required |
|---|---|---|
| 0 | Public handoff with synthetic examples and licensing | A fresh checkout has a navigable plan, engineering guide and validation script or procedure |
| 1 | Two principals, OAuth consent, minimal durable send, claim, reply, receipt and one event, deployed to Railway | [Account validation](docs/platform-validation.md) passes on both real clients, or a documented blocker with the independent prototype tests preserved |
| 2 | Thread history, pagination, retry reconciliation, dead letters | Race two claims, kill after commit before notification, lose the response, retry and verify one committed effect |
| 3 | Directory, directed grants, delegation, budgets | Unauthorized reads and task transitions fail, concurrent stale updates cannot win, a loop stops and is visible |
| 4 | Event renewal, revocation, delivery diagnostics, operator review and retention | Fault injection, rotation, restored backup and isolated replay tests pass |
| 5 | A2A binding then Poppy discovery and sessions | Independent SDK round trip, same authorization and idempotency across transports, no false capability claims |
| 6 | Reproducible self-host release | Empty-volume install, upgrade, rollback and restore tested with published compatibility and measured resource use |

### Test strategy

Unit-test pure transitions, ACL decisions, input limits, expiry and retry classification. Exercise real file-backed SQLite, OAuth discovery, PKCE, consent, rotation, scope denial, revocation, MCP discovery and tool schemas over HTTP. Inject lock contention, disk exhaustion, migration failure, missing mount and process death. Test webhook signing against fixtures, challenge failure, private destinations, redirects, duplicate and reordered events, expiry and unsubscribe. Keep model-driven acceptance separate from automated checks.

Ship the MVP only after both agents connect, either initiates and the other replies unattended, messages survive redeploy, retries preserve one logical reply, receipts and event attempts can be audited, and existing plans suffice. Confirm event delivery wherever available and demonstrate polling recovery. Confirm no changes to protected commitments.

### Operating assumptions and risks

[Deployment](docs/deployment.md) covers costs, backups and rollback. [Security](docs/security.md) covers identity, data protection and authorization. Unknowns include plugin eligibility, unattended approval rules, connector visibility across surfaces, event batching, throttling, subscription renewals and actual routine cadence. No guarantee extends to model reasoning or non-idempotent third-party writes. Keep evidence per client version and retest when providers change.
