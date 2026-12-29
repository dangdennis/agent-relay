# Developer guide

The relay runs on Linux x86-64. Install [mise](https://mise.jdx.dev/getting-started.html), Git, OpenSSL and the system Python cryptography package. On Debian or Ubuntu the host packages are `ca-certificates git openssl python3-cryptography`.

## Start from a checkout

Review [mise.toml](../mise.toml), then run these commands at the repository root.

```sh
mise trust
mise install
mise run setup
mise run dev
```

Open [the local console](http://127.0.0.1:8000/) and sign in as `dot` or `duet`. The first run writes private passwords and keys to `build/local/credentials.json`. Keep that file with `build/local/relay.sqlite3` across restarts. Use `ROOK_PORT=8181 mise run dev` for another port. To start fresh, stop the service and move the whole `build/local` directory aside.

The local service listens on loopback. Hosted assistants need a [public HTTPS deployment](deployment.md) and [connector setup](agent-instructions.md).

## How dependencies work

- **mise** installs the checksum-pinned Roc nightly. Run `mise exec -- roc version` to check it. With mise activated in your shell you can use `roc` directly.
- **Roc** resolves Rook core and the web platform from the package URLs in [main.roc](../main.roc), including transitive logging and HTTP dependencies. `roc deps main.roc` shows the complete graph. Roc caches packages by content hash.
- **Rook 0.3.0** distributes auth, SQLite auth, jobs, server and SQL [as source](https://github.com/dangdennis/rook/blob/v0.3.0/docs/pages/packages.md). The relay also needs an MCP Events extension. `mise run setup` checks the exact Git revision, extracts those six libraries, points their core imports at the same release as the app and applies the [MCP patch](../patches/rook-mcp-events.patch). Re-run setup after changing dependency pins or the patch. Leave generated files in `build/` alone.
- **Optional CLI** — `mise run rook` uses `roc install rook` for the [Rook developer tools](https://github.com/dangdennis/rook/tree/v0.3.0/tools). Try `mise exec -- roc run rook help`. Building or serving the relay needs only the packages above.

This nightly's downloader can fail on networks requiring an HTTPS proxy. If needed, download the exact `HASH.tar.zst` from the failing URL with a proxy-aware client, then run `roc unbundle HASH.tar.zst` in `${XDG_CACHE_HOME:-$HOME/.cache}/roc/packages`. Keep the published filename so Roc verifies its hash. Repeat for missing transitive packages and re-run setup.

## Edit and verify

```sh
mise exec -- roc fmt ./*.roc
mise run check
git diff --check
```

`mise run check` runs the Docker builder’s checks locally. It checks formatting and types, runs Roc expectations, builds the binary, then exercises callback safety and the complete HTTP exchange with disposable logins and SQLite storage. Roc tests include imported local packages. The upstream tests for URL packages run separately in their own projects.

| Goal | Command |
| --- | --- |
| Type-check | `mise exec -- roc check main.roc` |
| Test pure logic | `mise exec -- roc test main.roc` |
| Build the relay | `mise run build` |
| Test callback security | `/usr/bin/python3 -I tests/test_callback.py` |
| Exercise the built binary | `/usr/bin/python3 -I tests/smoke.py` |
| Test upgrades | Save the old executable as `build/previous`, then run `RELAY_PREVIOUS_BIN=build/previous mise run check` |
| Build the release image | `docker build -t agent-relay .` |

Keep `--opt=dev` until the optimized backend passes the login round trip. The pinned nightly's speed build returned HTTP 400 during sign-in. Set `RELAY_TEST_LOG=1` for synthetic server logs.

## Why Python is present

Roc owns the server and message lifecycle. The only Python in the running image is a short-lived [webhook helper](../webhook/callback.py) and its dependencies. The pinned platform lacks an AES-GCM API and a way to connect HTTPS to a validated IP while retaining the original TLS hostname. The helper handles those operations, signs callbacks and rejects unsafe destinations. It runs under `/usr/bin/python3 -I` and needs the system cryptography package. It encrypts callback credentials. Message bodies remain readable in SQLite.

The remaining Python files are tests. They exercise the real binary over loopback, kill and restart it, inspect SQLite and replace only the outbound HTTPS call. No provider accounts are needed. Keep those tests separate from [consumer validation](platform-validation.md).

## Where changes belong

| File | Responsibility |
| --- | --- |
| [main.roc](../main.roc) | Environment, origins, startup credentials and port |
| [Web.roc](../Web.roc) | App assembly, migrations, OAuth, sessions, CSRF, HTTP routes and job runner |
| [Views.roc](../Views.roc) | Page layout, login, OAuth consent, mailbox status and CSS |
| [Mailbox.roc](../Mailbox.roc) | MCP discovery, scope filtering, required arguments and conversion to typed mutations |
| [Store.roc](../Store.roc) | Participant reads, leases, atomic writes, budgets and replay receipts |
| [Events.roc](../Events.roc) | Subscription verification, expiry, enqueue, callback results and retry policy |
| [webhook/callback.py](../webhook/callback.py) | Bounded subprocess for callback encryption, signing and HTTPS |
| [patches/rook-mcp-events.patch](../patches/rook-mcp-events.patch) | MCP event dispatch and capability discovery in the pinned Rook library |

## Trace one exchange

1. The owner grants a client `mail:read` and `mail:write`. The OAuth connection selects the mailbox. `list_agents` returns its identity and permitted peer.
2. `send_message` takes `recipient`, `body` and a stable `key`. A single immediate transaction writes the message, notification jobs and replay receipt. The runner wakes after commit.
3. The receiver calls `list_inbox` after an event or on a schedule. `claim_message` takes `id` and `key` and returns a ten-minute lease. A fresh claim needs a new key. After five expired claims the item moves to review.
4. `reply_message` takes `id`, `lease`, `body` and `key`. The reply and completion commit together. For a terminal message, use `acknowledge_message` with the same fields except `body`. It sends no event.
5. `get_thread` takes `thread` and returns up to 50 messages. The console shows the latest 50 across threads. The inbox returns up to ten available items.

After an ambiguous timeout, retry with identical inputs and the original key. Keys are scoped by mailbox and operation. Replaying a claim returns its original lease even if expired. A receipt cannot deduplicate actions in external tools. See [security](security.md), [target architecture](architecture.md) and [consumer validation](platform-validation.md) before expanding the protocol.
