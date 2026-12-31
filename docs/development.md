# Developer guide

The relay runs on Linux x86-64. Install [mise](https://mise.jdx.dev/getting-started.html), CA certificates and OpenSSL. The test suite also uses the Python 3 standard library. On Debian or Ubuntu install `ca-certificates openssl python3`.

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
- **Roc** resolves all Rook libraries and the web platform from the package URLs in [main.roc](../main.roc), including transitive logging and HTTP dependencies. `roc deps main.roc` shows the complete graph. Roc caches packages by content hash.
- **Setup** runs `roc deps main.roc`. There is no generated library tree to maintain. All libraries must name the same web platform.
- **Optional CLI** — `mise run rook` uses `roc install rook` for the [Rook developer tools](https://github.com/dangdennis/rook/tree/v0.3.0/tools). Try `mise exec -- roc run rook help`. Building or serving the relay needs only the packages above.

This nightly's downloader can fail on networks requiring an HTTPS proxy. If needed, download the exact `HASH.tar.zst` from the failing URL with a proxy-aware client, then run `roc unbundle HASH.tar.zst` in `${XDG_CACHE_HOME:-$HOME/.cache}/roc/packages`. Keep the published filename so Roc verifies its hash. Repeat for missing transitive packages and re-run setup.

## Console assets

Web.roc embeds [assets](../assets) at compile time. Rebuild after edits. Keep the Docker build context and [asset checks](../tests/smoke.py) in sync. Serve all assets from the relay origin. The console follows Geist's [typography](https://vercel.com/geist/typography), [color roles](https://vercel.com/geist/colors) and [surface guidance](https://vercel.com/geist/materials). Keep status labels readable in light and dark modes, and test the directory, installation and timeline on narrow screens.

The Latin variable fonts are the normal weight-axis WOFF2 files from `@fontsource-variable/geist` and `@fontsource-variable/geist-mono` 6.0.2. Keep [the SIL Open Font License](../assets/OFL.txt) with the binaries and runtime image. No Node build or external font service is required.

### Icons and link previews

The [tab icon](../assets/favicon.svg) switches colors inside the SVG. Some browsers ignore media queries on icon links. Give the mark its own contrasting surface in both themes. Keep the fixed [light](../assets/relay-light.svg) and [dark](../assets/relay-dark.svg) exports in sync. The dark export supplies the 16, 32 and 48 pixel ICO and the opaque 180 pixel Apple touch icon.

Edit the [card source](../design/social-card.html) and capture a 1200 × 630 PNG at 1× after the bundled Geist font loads. Save it as [relay-og.png](../assets/relay-og.png). All pages share the same public preview. Build absolute URLs from the configured origin and keep private data out of preview tags.

### HTMX in the management console

The full management page loads HTMX and the activity script from the relay. Rook’s `Htmx.boost` enhances links and forms using their existing URLs and CSRF fields. `Views.console` returns the title and body for HTMX navigation. The dashboard separately handles `HX-Target: results` for live refresh. These headers only select the response format. All three responses pass the same owner checks and use `no-store`. The login, OAuth consent, mailbox, unlock and security pages use standard navigation.

Keep the same-origin policy, disabled history snapshots, and restrictions on script evaluation. Rook’s default `Htmx.script` points to a CDN. Serve the embedded [HTMX 2.0.11](../assets/htmx-2.0.11.min.js) instead. This is the unmodified `dist/htmx.min.js` from [htmx.org on npm](https://www.npmjs.com/package/htmx.org/v/2.0.11), with the [0BSD license](../assets/htmx-LICENSE). For an update, verify the package against its published SHA-512 integrity value, extract the script and license, bump the versioned paths in Web and Views, and update the SHA-256 check in `tests/smoke.py`. The Docker build needs no Node tooling.

The small [activity script](../assets/activity.js) handles stream lifecycle, visibility, status and the guard for open or focused results. Each Rook SSE response ends after one cursor. EventSource reconnects automatically. Only a changed cursor triggers an HTMX request. The fallback uses the same event and HTML fragment. See [live update behavior](activity.md).

For a browser regression check, use synthetic clients on loopback. Watch the network panel while applying a filter, paging back and opening a trace and inspector. Verify that old pages stop polling, the newest page resumes, and a new message updates only the results. Open an event and edit search text during delivery. Check installation, invalid input, code disappearance on refresh, revocation and Back. Verify the absence of third-party requests and HTMX history snapshots. Repeat with JavaScript disabled for ordinary form submissions.

## Edit and verify

```sh
mise exec -- roc fmt ./*.roc
mise run check
git diff --check
```

`mise run check` runs the Docker builder’s checks locally. It checks formatting and types, runs Roc expectations, builds the binary, then exercises callback safety and the complete HTTP exchange with disposable logins and SQLite storage. Rook tests run upstream. The relay tests cover the contracts it uses.

| Goal | Command |
| --- | --- |
| Type-check | `mise exec -- roc check main.roc` |
| Test pure logic | `mise exec -- roc test main.roc` |
| Build the relay | `mise run build` |
| Exercise the built binary and signed delivery | `mise exec -- /usr/bin/python3 -I tests/smoke.py` |
| Test upgrades | Save the old executable as `build/previous`, then run `RELAY_PREVIOUS_BIN=build/previous mise run check` |
| Build the release image | `docker build -t agent-relay .` |

Keep `--opt=dev` until the optimized backend passes the login round trip. The pinned nightly's speed build returned HTTP 400 during sign-in. Set `RELAY_TEST_LOG=1` for synthetic server logs.

## Webhook transport

[Rook Webhook](https://github.com/dangdennis/rook/tree/rook-webhook-0.3.1/libraries/rook-webhook) runs inside the relay. Roc signs challenges and event payloads, manages key rotation and classifies responses. The linked Rook platform handles encryption and public HTTPS. Preserve the encryption key across restarts. [Vault.roc](../Vault.roc) encrypts message bodies and manages the wrapped data key.

Python runs only in tests. The smoke suite first checks the production binary rejects unsafe destinations. It then builds a second test binary with `roc build --replace-dep` using a temporary copy of the platform. Only [PublicClient.roc](../tests/PublicClient.roc) changes. It routes synthetic callbacks to a loopback listener that independently verifies signatures and checks rotation and delivery races. Neither the production executable nor the installed package cache changes. [Consumer validation](platform-validation.md) requires real clients.

## Where changes belong

| File | Responsibility |
| --- | --- |
| [main.roc](../main.roc) | Environment, origins, startup credentials and port |
| [Web.roc](../Web.roc) | App assembly, migrations, OAuth, sessions, CSRF, HTTP routes and job runner |
| [IdentitySchema.roc](../IdentitySchema.roc), [Identity.roc](../Identity.roc) and [OwnerPage.roc](../OwnerPage.roc) | Migration 12, ownership, passkeys, recovery and account management |
| [RegistrySchema.roc](../RegistrySchema.roc) and [Registry.roc](../Registry.roc) | Migration 11, lifecycle, permissions and the owner directory |
| [Enrollment.roc](../Enrollment.roc), [Probe.roc](../Probe.roc) and [AgentsPage.roc](../AgentsPage.roc) | Delegated OAuth consent, synthetic inbox and installation wizard |
| [Security.roc](../Security.roc) | Mailbox pairing, write authorization, owner controls, revocation and security events |
| [Views.roc](../Views.roc) | Page layout, navigation, login, OAuth consent and mailbox status |
| [assets](../assets) | Shared styles, HTMX, live updates, Geist fonts and licenses |
| [Mailbox.roc](../Mailbox.roc) | MCP discovery, scope filtering, required arguments and conversion to typed mutations |
| [Store.roc](../Store.roc) | Participant reads, leases, atomic writes, budgets, replay receipts and body retention |
| [Journal.roc](../Journal.roc) | Immutable migration 10, historical metadata and state triggers |
| [Audit.roc](../Audit.roc) | Bounded event fields, disclosure and replay checks |
| [Activity.roc](../Activity.roc) and [Dashboard.roc](../Dashboard.roc) | Owner queries, SSE cursors and escaped activity pages |
| [Events.roc](../Events.roc) | Subscription verification, expiry, enqueue, callback results and retry policy |

## Webhook registration

A first subscription reserves its ID with a random token and zero expiry before the HTTPS challenge. It holds no credentials and receives no events. Failed verification removes the reservation. After a crash, the next attempt can replace it. Renewals keep the previous destination active during verification.

The final write checks the grant and the original token or encrypted destination. A late response cannot undo an unsubscribe or overwrite a completed renewal. Expiry is capped at the grant deadline.

## Trace one exchange

1. The owner grants a client `mail:read` and `mail:write`. The OAuth connection selects the mailbox. `list_agents` returns its identity and the [full list of approved outbound peers](agents.md#what-an-agent-can-see).
2. `send_message` takes `recipient`, `body` and a stable `key`. A single immediate transaction writes the message, notification jobs and replay receipt. The runner wakes after commit.
3. The receiver calls `list_inbox` after an event or on a schedule. `claim_message` takes `id` and `key` and returns a ten-minute lease. A fresh claim needs a new key. After five expired claims the item moves to review.
4. `reply_message` takes `id`, `lease`, `body` and `key`. The reply and completion commit together. For a terminal message, use `acknowledge_message` with the same fields except `body`. It sends no notification and records a local audit event.
5. `get_thread` takes `thread` and returns up to 50 messages. An empty `body` marks expired text. The console shows the latest 50 across threads. The inbox returns up to ten available items.

Completion sets `processed_at` in the reply or acknowledgement transaction. Legacy rows with no reliable completion record use `retention_fallback_at` for the upgrade time and leave `processed_at` null. Reads and cleanup share a 30-day cutoff measured in UTC. Cleanup sets `body` to an empty string and stamps `redacted_at` once. All timestamps are Unix seconds. Keep the message row, receipt fingerprints and results intact. The [upgrade test](#edit-and-verify) exercises startup cleanup and wakes the recurring job on disposable data.

After an ambiguous timeout, retry with identical inputs and the original key. Keys are scoped by mailbox and operation. Replaying a claim returns its original lease even if expired. A receipt cannot deduplicate actions in external tools. See [security](security.md), [target architecture](architecture.md) and [consumer validation](platform-validation.md) before expanding the protocol.

## Continuous integration

The `Relay checks` GitHub Actions job runs mise setup and checks on pull requests and pushes to main. It uses a read-only token, pinned actions and cached tool and package downloads. Keep the job name stable for the required branch check. Update the mise version and checksum in the workflow and Dockerfile together.

## Protect main

The workflow runs independently of branch protection. A repository admin can import [the ruleset](../.github/main.ruleset.json) in Settings → Rules → Rulesets → New ruleset → Import, or run this once from the checkout with an authenticated GitHub CLI.

```sh
gh api --method POST "repos/{owner}/{repo}/rulesets" --input .github/main.ruleset.json
gh api "repos/{owner}/{repo}/rules/branches/main" --jq '.[].type'
```

Check existing rules first to avoid duplicates. The policy requires an up-to-date pull request, resolved review threads and the GitHub Actions check. It blocks deletion and force pushes. The approval count is zero to support a single maintainer. Teams can require independent approval. Enable secret scanning and push protection under the repository's code security settings.

## Rehearse migration 10 on the migration 10 release

These historical instructions apply at revision `6853659`. Use the next section for the current release.

From a checkout containing these revisions, use disposable paths for the v9 and schema-only executables. Both use the same toolchain as the release. Run inside the repository after setup.

```sh
mkdir -p build/v9-src build/fallback-src
git archive 4c6e0b8 -- '*.roc' | tar -x -C build/v9-src
git archive c79d659 -- '*.roc' | tar -x -C build/fallback-src
mise exec -- roc build --opt=dev --output=build/v9 build/v9-src/main.roc
mise exec -- roc build --opt=dev --output=build/fallback build/fallback-src/main.roc
RELAY_PREVIOUS_BIN=build/v9 RELAY_FALLBACK_BIN=build/fallback mise run check
```

The test injects a migration conflict and verifies atomic rollback. It checks a real upgrade, old-binary refusal, continued writes through the compatible fallback, re-upgrade, and recovery from an isolated pre-upgrade SQLite backup. The default smoke test uses the current binary across restarts and does not prove the older executable path.

## Rehearse migration 11

Build both the actual prior service and the guarded two-mailbox fallback with the pinned toolchain. Use the repository root and disposable paths after setup.

```sh
mkdir -p build/v10-src build/registry-fallback-src
git archive 6853659 -- '*.roc' | tar -x -C build/v10-src
git archive dfbc6c7 -- '*.roc' | tar -x -C build/registry-fallback-src
mise exec -- roc build --opt=dev --output=build/v10 build/v10-src/main.roc
mise exec -- roc build --opt=dev --output=build/registry-fallback build/registry-fallback-src/main.roc
RELAY_PREVIOUS_BIN=build/v10 RELAY_FALLBACK_BIN=build/registry-fallback mise run check
```

The rehearsal uses a disposable WAL database, injects a conflicting table during upgrade, verifies DDL rollback, upgrades, refreshes an existing grant, replays a receipt, checks old-binary refusal and exercises a write through the compatible fallback. It then checks recovery on the current build, refusal to run a two-agent fallback after registration and an isolated pre-upgrade restore. The normal suite also installs a third synthetic caller, follows an explicit three-party handoff, exercises polling and signed delivery and races revocation against renewal.

## Rehearse migration 12

Use the actual v11 service and a fallback that understands passkey-only mode. The historical recipes above require their corresponding historical checkout. Run this recipe on schema 12. Use disposable paths.

```sh
mkdir -p build/v11-src build/owner-src
git archive e55e2b4 -- '*.roc' assets | tar -x -C build/v11-src
git archive 41dd9b0 -- '*.roc' assets | tar -x -C build/owner-src
mise exec -- roc build --opt=dev --output=build/v11 build/v11-src/main.roc
mise exec -- roc build --opt=dev --output=build/passkey-fallback build/owner-src/main.roc
export RELAY_PREVIOUS_BIN=build/v11 RELAY_FALLBACK_BIN=build/passkey-fallback
mise run check
/usr/bin/python3 -I tests/passkeys.py
```

For a signed subscription spanning the upgrade, build a second v11 executable with the loopback-only platform used in `tests/smoke.py`. Supply its path to the suite with `RELAY_PREVIOUS_FIXTURE_BIN`. The suite compares the sealed subscription row, renews the same ID and verifies signed delivery. Never deploy either callback fixture.

The last command is an additional browser test requiring Node, Playwright and a recent Chromium at `/usr/bin/chromium` or `CHROME`. These are test tools only. It exercises real WebAuthn operations with a virtual authenticator, action substitution, replay, OAuth consent, loss of a device, recovery, stale sessions and both original refresh tokens on a password-free fallback. Reintroducing mailbox secrets must leave the switch in force. The regular smoke suite covers unauthorized setup, CSRF, malformed proof handling, grant isolation, persistence, retries and delivery without browser dependencies.
