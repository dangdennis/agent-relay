# Consumer acceptance record

**Pending.** No account-level pass is inferred from local mocks, provider documentation or an HTTP 2xx.

1. Use synthetic names and test data. Disable paid overages. Connect the two actual agents using the [setup guide](agent-instructions.md). Verify tool listings, identities, scope denial and refresh after one hour.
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
