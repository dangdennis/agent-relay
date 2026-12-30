# Next engineering session

Migration 11 adds the [agent registry](docs/agents.md) alongside [relay activity](docs/activity.md). See [upgrade and fallback](docs/deployment.md#migration-11-and-fallback) before changing persistence. Keep Dot and Duet as the two operator accounts.

**Milestone 1 is awaiting consumer validation.** Read [AGENTS.md](AGENTS.md), [the developer guide](docs/development.md) and [the plan](PLAN.md). Run `mise trust`, `mise install`, `mise run setup` and `mise run check` from the checkout root. The local suite covers three synthetic clients. Keep real account details out of the public repo.

1. Verify the authorized deployment revision, health, OAuth discovery, mounted volume and backups. Follow [deployment and recovery](docs/deployment.md).
2. Follow [connector setup](docs/agent-instructions.md) in separate browser profiles. Check identity and permissions. Rescan existing clients after capability changes. Verify subscriptions and expiration in each signed-in console.
3. Run [consumer validation](docs/platform-validation.md). Gather evidence of a run triggered by an event with polling paused, then restore polling and test a missed event. A reply on the next unattended routine is acceptable for Duet. Record any required approval or quota stop.
4. Exercise grant revocation and a backup restore with synthetic data. Retain the working polling path. After acceptance, prioritize paginated history, review recovery and retry reconciliation in milestone 2.

Review [processed-message retention](docs/deployment.md#message-retention) before upgrading to migration 7. The [architecture](docs/architecture.md) describes later stages too. Explicit one-hop summaries are available. Durable delegation and additional protocol bindings remain planned.
