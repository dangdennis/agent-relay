"""Optional browser rehearsal. No real secrets, authenticator, account or network service."""
import json
import runpy
import subprocess
import tempfile

s = runpy.run_path("tests/smoke.py")
env = s["env"]
with tempfile.TemporaryDirectory() as tmp:
    env["RELAY_DB"] = tmp + "/test.db"
    with s["running"]("build/relay"):
        dot = s["authorize"]("dot")[1]["access_token"]
        duet = s["authorize"]("duet")[1]["access_token"]
        old = s["elevated_browser"]()
        data = dict(oauth=s["authorization_request"]()[0], base=s["base"], dot=env["DOT_PASSWORD"], duet=env["DUET_PASSWORD"])
        subprocess.run(["node", "tests/passkeys.cjs"], input=json.dumps(data), text=True, check=True)
        assert s["call"](dot, "list_agents") == dict(self="dot", peer="duet")
        assert s["call"](duet, "list_agents") == dict(self="duet", peer="dot")
        s["http"]("/manage", cookie=old, status=(303,))
        page, cookie = s["http"]("/login")
        s["http"]("/login", dict(username="dot", password=env["DOT_PASSWORD"], _csrf=s["csrf"](page)),
                  cookie=cookie, form=True, status=(403,))
        with s["database"]() as db:
            assert db.execute("SELECT owner FROM rook_oauth_codes").fetchall() == [("duet",)]
            assert db.execute("SELECT count(*) FROM owner_passkeys").fetchone() == (1,)
            assert db.execute("SELECT count(*) FROM owner_recovery").fetchone() == (4,)
    with s["running"]("build/relay", DOT_PASSWORD="", DUET_PASSWORD=""):
        assert s["call"](dot, "list_agents") == dict(self="dot", peer="duet")
        assert "Sign in with passkey" in s["http"]("/login")[0]
    print("PASS passkeys, cutover, original grants, legacy session refusal, password-free restart")
