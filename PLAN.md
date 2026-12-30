# Agent Relay implementation plan

For the v2 proposal, start with the [repository review](docs/v2-review.md) and [migration plan](docs/v2-plan.md). The milestones below describe the original two-agent rollout.

Build one private mailbox service per owner. Begin with two independently authorized agent connections. Preserve the calendar as the scheduling authority and the spreadsheet as the structured tracker. Keep scheduling, planning, inference and Google credentials outside this process.

## Decision and feasibility

[Research and evidence](docs/research.md) distinguish published features from hypotheses. An eligible Dot can subscribe to a signed event. Duet can run a routine. Whether both will call this particular server and write replies unattended remains the release gate. Hours of latency until the next scheduled run are acceptable. Flag expired requests instead of acting on stale instructions. If a provider requires per-message approval, record that limitation and pause feature expansion. Do not purchase model usage or replace a consumer agent to make the test pass.

Use one Roc/Rook process, SQLite WAL on a persistent volume and in-process Rook Jobs. The owner operates the service on Railway or another Linux host. A single writer and brief deploy interruptions are acceptable. Revisit Postgres only for measured contention, replicas or failover. [Architecture](docs/architecture.md) defines the target records, states and guarantees. [Protocol decisions](docs/protocols.md) cover MCP, optional standards and interoperability.

## Milestones and exit tests

| Phase | Change | Evidence required |
|---|---|---|
| 0 | Public handoff with synthetic examples and licensing | A fresh checkout has a navigable plan, engineering guide and validation script or procedure |
| 1 | Two principals, OAuth consent, minimal durable send, claim, reply, receipt and one event, deployed to Railway | [Account validation](docs/platform-validation.md) passes on both real clients, or a documented blocker with the independent prototype tests preserved |
| 2 | Thread history, pagination, retry reconciliation, dead letters | Race two claims, kill after commit before notification, lose the response, retry and verify one committed effect |
| 3 | Directory, directed grants, delegation, budgets | Unauthorized reads and task transitions fail, concurrent stale updates cannot win, a loop stops and is visible |
| 4 | Event renewal, revocation, delivery diagnostics, operator review and retention | Fault injection, rotation, restored backup and isolated replay tests pass |
| 5 | A2A binding then Poppy discovery and sessions | Independent SDK round trip, same authorization and idempotency across transports, no false capability claims |
| 6 | Reproducible self-host release | Empty-volume install, upgrade, rollback and restore tested with published compatibility and measured resource use |

## Test strategy

Unit-test pure transitions, ACL decisions, input limits, expiry and retry classification. Exercise real file-backed SQLite, OAuth discovery, PKCE, consent, rotation, scope denial, revocation, MCP discovery and tool schemas over HTTP. Inject lock contention, disk exhaustion, migration failure, missing mount and process death. Test webhook signing against fixtures, challenge failure, private destinations, redirects, duplicate and reordered events, expiry and unsubscribe. Keep model-driven acceptance separate from automated checks.

Ship the MVP only after both agents connect, either initiates and the other replies unattended, messages survive redeploy, retries preserve one logical reply, receipts and event attempts can be audited, and existing plans suffice. Confirm event delivery wherever available and demonstrate polling recovery. Confirm no changes to protected commitments.

## Operating assumptions and risks

[Deployment](docs/deployment.md) covers costs, backups and rollback. [Security](docs/security.md) covers identity, data protection and authorization. Unknowns include plugin eligibility, unattended approval rules, connector visibility across surfaces, event batching, throttling, subscription renewals and actual routine cadence. No guarantee extends to model reasoning or non-idempotent third-party writes. Keep evidence per client version and retest when providers change.
