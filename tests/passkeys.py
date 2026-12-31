"""Optional browser rehearsal. No real secrets, authenticator, account or network service."""
import json
import os
import runpy
import subprocess
import tempfile

s = runpy.run_path("tests/smoke.py")
env = s["env"]
with tempfile.TemporaryDirectory() as tmp:
    env["RELAY_DB"] = tmp + "/test.db"
    with s["running"](os.environ.get("RELAY_PREVIOUS_BIN", "build/relay")):
        cid, dot_grant = s["authorize"]("dot")
        dot = dot_grant["access_token"]
        duet_client, duet_grant = s["authorize"]("duet")
        duet = duet_grant["access_token"]
        old = s["elevated_browser"]()
    with s["running"]("build/relay"):
        data = dict(oauth=s["authorization_request"]()[0], base=s["base"], dot=env["DOT_PASSWORD"], duet=env["DUET_PASSWORD"])
        subprocess.run(["node", "tests/passkeys.cjs"], input=json.dumps(data), text=True, check=True)
        assert s["call"](dot, "list_agents") == s["original_pair"]("dot")
        assert s["call"](duet, "list_agents") == s["original_pair"]("duet")
        s["http"]("/manage", cookie=old, status=(303,))
        page, cookie = s["http"]("/login")
        s["http"]("/login", dict(username="dot", password=env["DOT_PASSWORD"], _csrf=s["csrf"](page)),
                  cookie=cookie, form=True, status=(403,))
        with s["database"]() as db:
            assert db.execute("SELECT owner FROM rook_oauth_codes").fetchall() == [("duet",)]
            assert db.execute("SELECT count(*) FROM owner_passkeys").fetchone() == (1,)
            assert db.execute("SELECT count(*) FROM owner_recovery").fetchone() == (4,)
    fallback = os.environ.get("RELAY_FALLBACK_BIN", "build/relay")
    with s["running"](fallback, DOT_PASSWORD="", DUET_PASSWORD=""):
        assert "Sign in with passkey" in s["http"]("/login")[0]
        for client, grant, owner in [(cid, dot_grant, "dot"), (duet_client, duet_grant, "duet")]:
            data = dict(client_id=client, grant_type="refresh_token", refresh_token=grant["refresh_token"])
            refreshed = json.loads(s["http"]("/oauth/token", data, form=True)[0])
            grant.update(refreshed)
            assert s["call"](grant["access_token"], "list_agents")["self"] == owner
    # Reintroducing the original variables cannot reactivate legacy sign-in.
    with s["running"]("build/relay"), s["database"]() as db:
        assert "Sign in with passkey" in s["http"]("/login")[0]
        assert s["call"](dot_grant["access_token"], "list_agents") == s["original_pair"]("dot")
        assert s["call"](duet_grant["access_token"], "list_agents") == s["original_pair"]("duet")
        if os.environ.get("RELAY_PREVIOUS_BIN"):
            assert db.execute("SELECT count(refreshed) FROM grant_continuity").fetchone() == (2,)
    print("PASS passkeys, cutover, original grants, legacy session refusal, password-free restart")
