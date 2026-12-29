# Developer guide

Agent Relay is one Roc HTTP service built on Rook. It has two fixed mailboxes, one SQLite file and an in-process notification worker. You can test the entire message exchange without a provider account.

## Start from a checkout

Use Linux x86-64. On Debian or Ubuntu, install the host tools and run the following from the repository root.

```sh
sudo apt-get install ca-certificates curl git zstd python3 python3-cryptography
scripts/setup
scripts/check
scripts/dev
```

Open [the local console](http://127.0.0.1:8000/) and sign in as `dot` or `duet`. Use the matching password in `build/local/credentials.json`. Keep this file private. The launcher binds to loopback, generates independent credentials once and reuses `build/local/relay.sqlite3`. To change ports, use `ROOK_PORT=8181 scripts/dev`. Stop with Ctrl+C. For a clean sandbox, stop the service and move the entire `build/local` directory aside.

The console shows messages, subscriptions and approved connections. The automated test clients in `tests/smoke.py` exercise the MCP endpoint. For hosted clients use a [public HTTPS deployment](deployment.md) and the [connector setup guide](agent-instructions.md).

## Edit and verify

```sh
build/roc/roc fmt ./*.roc
scripts/check
git diff --check
```

`scripts/setup` verifies archive hashes and the Rook v0.3.0 commit, copies dependencies into `build/` and applies `scripts/events.patch`. Re-run it after changing pins or the patch. Never edit the generated copies. The pinned compiler is `nightly-2026-12-26-fe36e5c`. The default optimized backend returned HTTP 400 during sign-in. Keep `--opt=dev` until a replacement passes the complete HTTP suite.

`scripts/check` runs the same checks as the Docker builder. It checks Roc formatting and types, runs Roc expectations including upstream library tests, builds the relay and runs both Python suites. It needs a free loopback port. The test database and logins are disposable and separate from `scripts/dev`.

| When working on | Fast feedback |
| --- | --- |
| Types and pure logic | `build/roc/roc check main.roc` and `build/roc/roc test main.roc` |
| Callback policy and key rotation | `/usr/bin/python3 -I tests/test_callback.py` |
| HTTP or SQL | `build/roc/roc build --opt=dev --output=build/relay main.roc` then `/usr/bin/python3 -I tests/smoke.py` |
| Upgrade compatibility | Save the old binary before rebuilding, then run `RELAY_PREVIOUS_BIN=build/previous /usr/bin/python3 -I tests/smoke.py` |
| Release image | `docker build -t agent-relay .` on Linux amd64 |

Set `RELAY_TEST_LOG=1` for synthetic server logs. A missing `cryptography` import usually means the system package is missing from `/usr/bin/python3`. The callback helper runs in isolated mode and ignores the active virtual environment. The smoke receiver replaces just the HTTPS call, verifies signatures and never contacts a provider.

## Where changes belong

| File | Responsibility |
| --- | --- |
| [main.roc](../main.roc) | Environment, origins, startup credentials and port |
| [Web.roc](../Web.roc) | App assembly, migrations, OAuth, sessions, CSRF, HTTP routes and job runner |
| [Views.roc](../Views.roc) | Escaped login and mailbox HTML, subscription status and CSS |
| [Mailbox.roc](../Mailbox.roc) | MCP discovery, scope filtering, required arguments and conversion to typed mutations |
| [Store.roc](../Store.roc) | Participant reads, leases, atomic writes, budgets and replay receipts |
| [Events.roc](../Events.roc) | Subscription verification, expiry, enqueue, callback results and retry policy |
| [scripts/callback.py](../scripts/callback.py) | Bounded subprocess for callback encryption, signing and HTTPS |
| [scripts/events.patch](../scripts/events.patch) | MCP event dispatch and capability discovery in the pinned Rook library |

## Trace one exchange

1. The owner grants a client `mail:read` and `mail:write`. The OAuth connection selects the mailbox. `list_agents` returns its identity and permitted peer.
2. `send_message` takes `recipient`, `body` and a stable `key`. A single immediate transaction writes the message, notification jobs and replay receipt. The runner wakes after commit.
3. The receiver calls `list_inbox` after an event or on a schedule. `claim_message` takes `id` and `key` and returns a ten-minute lease. A fresh claim needs a new key. After five expired claims the item moves to review.
4. `reply_message` takes `id`, `lease`, `body` and `key`. The reply and completion commit together. For a terminal message, use `acknowledge_message` with the same fields except `body`. It sends no event.
5. `get_thread` takes `thread` and returns up to 50 messages. The console shows the latest 50 across threads. The inbox returns up to ten available items.

After an ambiguous timeout, retry with identical inputs and the original key. Keys are scoped by mailbox and operation. Replaying a claim returns its original lease even if expired. A receipt cannot deduplicate actions in external tools. See [security](security.md), [target architecture](architecture.md) and [consumer validation](platform-validation.md) before expanding the protocol.
