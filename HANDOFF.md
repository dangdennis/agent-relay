# Next engineering session

The released service uses [registry migration 11](docs/deployment.md#migration-11-and-fallback). The next change is the [passkey and connection migration](docs/identity-migration.md). Start by extending the previous-binary test to exercise schema 11. Keep the current MCP grants and the Railway origin stable. The password-based personal account draft is superseded. Keep it out of the release.

**Milestone 1 is awaiting consumer validation.** Read [AGENTS.md](AGENTS.md), [the developer guide](docs/development.md) and [the plan](PLAN.md). Run `mise trust`, `mise install`, `mise run setup` and `mise run check` from the checkout root. The local suite covers three synthetic clients. Keep real account details out of the public repo.

1. Verify the authorized deployment revision, health, OAuth discovery, mounted volume and backups. Follow [deployment and recovery](docs/deployment.md).
2. For existing clients, use the [connection migration checks](docs/platform-validation.md#connection-migration-checks) without disconnecting either provider. Use [connector setup](docs/agent-instructions.md) only for new schema 11 installations.
3. Run [consumer validation](docs/platform-validation.md). Gather evidence of a run triggered by an event with polling paused, then restore polling and test a missed event. A reply on the next unattended routine is acceptable for Duet. Record any required approval or quota stop.
4. Exercise grant revocation and a backup restore with synthetic data. Retain the working polling path. After acceptance, prioritize paginated history, review recovery and retry reconciliation in milestone 2.

Review [processed-message retention](docs/deployment.md#message-retention) before upgrading to migration 7. The [architecture](docs/architecture.md) describes later stages too. Explicit one-hop summaries are available. Durable delegation and additional protocol bindings remain planned.
