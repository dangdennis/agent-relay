# Consumer acceptance record

**Pending.** No account-level pass is inferred from local mocks, provider documentation or an HTTP 2xx.

## Connection migration checks

Use the existing connections on the same public endpoint. Agree on harmless synthetic traffic with the owner. Record only UTC windows, product versions, outcomes and whether consent was requested. Keep identifiers, secrets and personal messages out of public evidence. A provider that lacks a feature can be marked inapplicable with a reason.

| Evidence to compare before and after cutover | Dot · OpenAI | Duet · Anthropic |
| --- | --- | --- |
| Original authorization succeeds with unchanged scopes and tool list | Pending | Pending |
| `list_agents` returns the expected `self`, `active` status and intended destination in `peers` | `dot` → `duet` pending | `duet` → `dot` pending |
| Normal refresh recorded for the existing grant after access expiry | Pending | Pending |
| Initiate a synthetic message, receive the other direction, claim, reply or acknowledge, inspect the resulting trace | Pending | Pending |
| Polling can recover work without a notification | Pending | Pending |
| Existing signed subscription renews and delivers where enabled | Pending | Pending |
| Repeat identity and scope checks after password retirement and restart | Pending | Pending |

1. Check the [migration invariants](identity-migration.md#invariants) with redacted audit evidence. Compare a second session using the same authorization if available. It must retain the same mailbox, limits and rights. Missing source hints must leave the source unknown. A matching display name alone cannot prove grant continuity.
2. Verify renewal using the [per-grant comparison](identity-migration.md#2-add-ownership-without-changing-access). A mailbox-level refresh event alone is ambiguous when several grants share one agent. Avoid manually replaying a live refresh token. A successful tool call by itself cannot distinguish refresh from a new login. Keep the result pending if evidence is missing.
3. Check one logical response and delivery history per operation. Record callback acceptance, retrieval, completion and unattended activation separately. Verify web sign-out does not disconnect clients and a new owner session can manage both.
4. Test disconnection, replay of consumed tokens, suspension races, adverse conditions and rollback only on disposable fixtures. If an existing provider requests fresh consent, record the exception and follow the [reconnect procedure](identity-migration.md#when-a-client-requires-new-authorization).

## Original two-agent acceptance

Use disposable test connections for this procedure. Do not apply its disconnect step to the owner's working connections during migration.

1. Use synthetic names and test data. Disable paid overages. Connect test instances on the two real clients using the [setup guide](agent-instructions.md). Verify tool listings, identities, scope denial and refresh after one hour.
2. Ask each sender to initiate three unique requests. Close both clients before the scheduled test. Record UTC times for enqueue, callback acceptance, inbox fetch, claim, reply and final acknowledgement. Separate initiated requests from unattended receiving runs. Do not paste context between agents.
3. With Dot polling temporarily paused, prove a new event led to a run. Restore polling and test a missed event. For Duet require a reply on the next scheduled routine, even hours later. Record prompts, quota stops and scheduling drift as observed outcomes.
4. Queue a synthetic conflict, redeploy, retry the original key and verify one logical reply. Check that the suggested alternative leaves the confirmed commitment untouched. Repeat with duplicate events and a dropped tool response.
5. Disconnect the connectors, verify old grants and subscriptions stop, and check billing. Publish only sanitized counts, dates, surface versions and pass/fail findings.

| Gate | Result |
|---|---|
| Dot plugin, event and fallback | Untested |
| Duet routine and unattended write | Untested |
| Bidirectional 3 + 3, no context transfer | Untested |
| Refresh, restart, retry, revocation | Untested on consumer hosts |
| Unchanged calendar and no API charges | Untested |

## Personal Gemini

Follow the [Phase 4 test](phase-4.md#one-guided-test-in-personal-gemini) with an isolated identity and no peers. Keep the results separate from the Dot and Duet tests.

| Gate | Result |
| --- | --- |
| Custom apps on this personal account | Unverified |
| Public OAuth registration and identity | Unverified |
| Interactive retrieval, claim and acknowledgement | Unverified |
| Renewal after access expiry | Unverified |
| Unattended writes | Unverified. Google documents confirmation for writes. |

## Automated evidence

The native Linux build passed `tests/smoke.py` with synthetic Dot, Duet and a third OAuth client. The third client has a separate enrollment code, identity check, isolated delivery test, route restrictions, credential rotation and revocation. The test uses real HTTP, an on-disk database, process death and restart, concurrent claims, scope restrictions, duplicate sends and replies, lease expiry, review, conversation limits, subscription expiry, refresh and revocation. It also simulates a decision sent from the coach to the planner and checks that replaying the acknowledgement leaves exactly one message in the thread.

The production binary rejects unsafe destinations. A separate test build redirects synthetic callbacks to loopback. The receiver checks signatures, key rotation and the event payload. Tests pause verification during competing renewals and unsubscribes, and check that `refreshBefore` respects grant expiry. A delayed HTTP 410 can remove only the subscription version that received it. Rook tests mixed public and private DNS answers, challenge rejection and legacy credential decryption. No real consumer run is implied.
