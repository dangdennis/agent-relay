# Phase 4 · Protocol compatibility and the personal Gemini test

Start with the existing HTTPS `/mcp` endpoint and polling. The shortest path to Gemini is the custom app option in the consumer web app, if the account offers it. No new deployment, Google API key, Gmail permission or production traffic between agents is needed for this check.

## Who tests what

| Check | Who runs it | Evidence of success |
| --- | --- | --- |
| Relay compatibility | Maintainer, using synthetic clients on loopback | The original Dot and Duet tools still work. A third client enrolls, reads only its probe, claims it and acknowledges it. Retries return the same result. |
| Consumer availability and consent | Owner, in a personal Gemini browser session | Custom apps is available, discovery works, and the relay shows the expected destination and new identity. |
| Verified delivery | Owner triggers one prompt, relay verifies each step | The installer shows **Authenticated**, **Test retrieved**, **Claimed** and **Acknowledged** as complete for the new ID. |
| Session renewal | Owner repeats the identity read after access token expiry | The same identity can read without reconnecting. Record any consent prompt or need to relink. A successful read alone cannot establish which refresh flow the client used. |
| Unattended operation | Separate follow-up, only on supported clients | Evidence of a new provider run without a user initiating it, plus the corresponding relay events. Interactive success leaves this unverified. |

Record the UTC date, product surface, last completed step and any confirmation required in the [acceptance record](platform-validation.md). Keep passwords, codes, URLs with parameters, headers, leases, message bodies and screenshots containing secrets out of reports.

## One guided test in personal Gemini

1. **Check availability first.** In [Gemini on the web](https://gemini.google.com/), look under Settings → Connected Apps, possibly under Personal Intelligence, for **Custom apps**. [Google lists](https://support.google.com/gemini/answer/17209137?hl=en) a US personal account, age 18+, English and History on. If unavailable or the privacy settings are unsuitable, stop here. Leave existing settings and agent connections alone.
2. **Create an isolated identity.** In the same browser profile, sign in to the relay and choose **Agents**. Confirm the other mailbox password. Choose **Install agent → Google → Poll inbox**. Use a fresh ID such as `gemini-test`, a display name, **No peer** and **No access**. Leave capabilities blank. Register and keep this tab open. The ID stays reserved even after revocation.
3. **Connect.** Paste only the HTTPS server URL from the wizard into Gemini's custom app field. On the relay's own consent page verify the client and destination, select the new ID and enter the one-use code within ten minutes. Never put that code into Gemini. Cancel if only Dot or Duet is offered, the destination is unexpected, or a client secret is required.
4. **Verify.** In a new Gemini chat, select the connected app with `@` and use the test prompt from step 6 of the wizard. It checks `list_agents` for the chosen ID in `testing`, reads the isolated inbox, claims the synthetic item and acknowledges it. Review each write prompt. Stop on any unexpected identity, item or operation. Select **Refresh test status** in the relay. A grant alone leaves authenticated use and delivery unproven.
5. **Finish.** Leave the agent in testing for the renewal check, then disconnect the test app in Gemini and revoke just that test identity in the relay. Skip activation. If a step fails, report only the stage and a sanitized error. Keep personal summaries and all real routes disabled until a separate policy review.

Google documents manual confirmation for writes, so plan for interactive use. No direct consumer A2A installation path has been established. The [Gemini API](https://ai.google.dev/gemini-api/docs/tools), [managed agents](https://ai.google.dev/gemini-api/docs/agents) and administrator-managed [Gemini Enterprise A2A](https://docs.cloud.google.com/gemini/enterprise/docs/register-and-manage-an-a2a-agent) have separate setup and permissions. None demonstrates what this personal account can do. Connecting the relay does not grant access to Google services or change independent connector permissions.

## Implementation increments

### A. Exercise existing MCP with an independent client

Run `mise run check` on a disposable database. [The smoke suite](../tests/smoke.py) already uses real HTTP, dynamic registration, S256 PKCE, scoped tokens, test inboxes and live revocation. It covers legacy initialization and [MCP 2026-07-28](https://modelcontextprotocol.io/docs/2026-07-28/learn/versioning) discovery. Add a separate compatibility test with a pinned independent client against the same binary. Exercise discovery through tool calls on both paths, partial scopes, wrong resource, mismatched redirect, replay after a lost response, renewal and denial after revocation. Keep this client out of the runtime image.

Compare [MCP authorization](https://modelcontextprotocol.io/specification/2026-07-28/basic/authorization) and [Google's OAuth guidance](https://developers.google.com/connected-apps/mcp/oauth) with observed behavior. Rook supports public clients with token endpoint method `none` and rotating refresh tokens. Google's optional Persistent Linking flow describes reusing a refresh token. Test ordinary renewal first. If the client requires a different contract, record the precise failure, reproduce it in Rook and review the security implications before enabling it. Preserve rotation and current Dot and Duet grants.

### B. Run the personal account check

Use the steps above. Record an interactive pass, a specific blocked step or an unavailable feature. Keep scheduled runs and webhook delivery as independent checks. No synthetic client can establish an account entitlement.

### C. Map telemetry without exporting private data

Pin the [OpenTelemetry MCP conventions](https://github.com/open-telemetry/semantic-conventions-genai/blob/main/docs/mcp/README.md) at implementation. Map observed server calls to spans with allowlisted method, outcome and timing. Link asynchronous work using internal causal IDs. Keep authoritative audit writes in the existing transactions. Never infer model calls or provider execution. Start with an in-memory test sink and export disabled. Inject unique synthetic secrets, arguments and message text and assert that none appear in the captured output. Verify that sink failure cannot block messaging.

### D. Prototype one private A2A binding only when there is a client

Use the [A2A 1.0 specification](https://a2a-protocol.org/latest/specification/) and an independent test client in isolation. Start with a minimal relay Agent Card and an authenticated `SendMessage` mapped to the existing credential, permission, receipt and trace paths. Test denied discovery, subject-scoped external IDs, duplicate requests, malformed inputs and cross-thread reads. Do not advertise full support. Wait for durable tasks before exposing task methods, cancellation or background execution. Add agent REST endpoints only for a concrete client that needs them.

Keep one domain model in Roc. Reusable transport and OAuth fixes belong in Rook. For each increment test the existing clients, review the security and UI boundaries, then release independently. No database migration is needed for this plan or for the guided test. If a later binding needs persistent external IDs, rehearse an additive migration and a compatible fallback on synthetic data before rollout.
