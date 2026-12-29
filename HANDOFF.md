# Next Codex session

**Milestone 1 is awaiting consumer validation.** Read AGENTS.md, PLAN.md and docs/platform-validation.md. Run the commands in README.md from the repository root. Use the tested native dev backend. On the pinned compiler the default speed build returned HTTP 400 on login even after type checking passed. Keep the HTTP suite in the Docker build.

The prototype has two fixed mailbox logins, OAuth PKCE/DCR, seven MCP tools and one webhook event. Web.roc adapts the Rook agents example, Mailbox.roc owns the transactional writes and Events.roc owns subscriptions and Rook Jobs. scripts/events.patch extends discovery and dispatch against the pinned dependency. scripts/callback.py is a finite HTTPS helper. Re-run scripts/setup after patch changes.

1. Locate the existing Railway project through the authorized workspace. Check the live revision, /health, OAuth discovery and volume backups. Never publish deployment secrets. Use synthetic data.
2. Follow docs/agent-instructions.md in separate browser profiles. Rescan an existing connector after adding events. Only the owner can grant access. Confirm each client's mail:read and mail:write grants with list_agents.
3. Run docs/platform-validation.md on both actual consumer accounts. Record the activation evidence and limits. A callback receipt is insufficient. If approval blocks a routine, record the blocked step. Keep the polling path available.
4. After the gate, implement milestone 2. Add paginated history, review and recovery for exhausted leases, sender-facing receipts, bounded retention and better operator diagnostics. The current console lists recent messages and can disconnect grants. A backup restoration drill, quota observations, task delegation and future protocol adapters remain open.

Keep identity and deployment details private. No A2A, Poppy, Google credentials, LLM API keys or automatic purchases are needed for this test.
