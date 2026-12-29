"""Exercise the built binary, OAuth and real SQLite. No external services."""

import base64
import hashlib
import html
import json
import os
import re
import secrets
import socket
import sqlite3
import subprocess
import tempfile
import time
from concurrent.futures import ThreadPoolExecutor
from contextlib import contextmanager
from http.client import HTTPConnection
from pathlib import Path
from urllib.parse import parse_qs, urlencode, urlsplit

with socket.socket() as sock:
    sock.bind(("127.0.0.1", 0))
    port = sock.getsockname()[1]
base = f"http://127.0.0.1:{port}"
env = dict(
    RELAY_LOCAL="1",
    ROOK_WEBHOOK_BIN=str(Path("tests/receiver.py").resolve()),
    ROOK_PORT=str(port),
    DOT_PASSWORD=secrets.token_hex(20),
    DUET_PASSWORD=secrets.token_hex(20),
    SECRET_KEY=secrets.token_hex(32),
    WEBHOOK_ENCRYPTION_KEY=secrets.token_hex(32),
)


def http(path, data=None, *, form=False, cookie="", token="", status=(200,), headers=None):
    conn = HTTPConnection("127.0.0.1", port, timeout=10)
    h = dict(headers or {})
    if token:
        h["Authorization"] = "Bearer " + token
    if cookie:
        h["Cookie"] = cookie
    if data is not None:
        h["Content-Type"] = "application/x-www-form-urlencoded" if form else "application/json"
        data = urlencode(data, doseq=True) if form else json.dumps(data)
    conn.request("POST" if data is not None else "GET", path, data, h)
    res = conn.getresponse()
    body = res.read().decode()
    conn.close()
    assert res.status in status, (path.split("?")[0], res.status, body[:150])
    return body, res.getheader("Set-Cookie", "").split(";")[0]


def csrf(body):
    return re.search('name="_csrf" value="([^"]+)"', body)[1]


sessions = {}


def authorize(user, scopes=("mail:read", "mail:write")):
    callback = "https://agent.example/callback"
    cid = json.loads(
        http(
            "/oauth/register",
            dict(client_name="Test", redirect_uris=[callback], token_endpoint_auth_method="none"),
            status=(201,),
        )[0]
    )["client_id"]
    login, cookie = http("/login")
    _, cookie = http(
        "/login",
        dict(username=user, password=env[user.upper() + "_PASSWORD"], _csrf=csrf(login)),
        form=True,
        cookie=cookie,
        status=(302, 303),
    )
    sessions[user] = cookie
    verifier = secrets.token_urlsafe(48)
    challenge = (
        base64.urlsafe_b64encode(hashlib.sha256(verifier.encode()).digest()).decode().rstrip("=")
    )
    target = "/oauth/authorize?" + urlencode(
        dict(
            client_id=cid,
            response_type="code",
            redirect_uri=callback,
            code_challenge=challenge,
            code_challenge_method="S256",
            resource=base + "/mcp",
            state="test",
        )
    )
    consent, current = http(target, cookie=cookie)
    assert f"You are signed in as {user}." in consent
    assert "Access goes to agent.example." in consent
    assert all(f'value="{scope}"' in consent for scope in scopes)
    assert 'value="deny"' in consent
    response, _ = http(
        target,
        dict(answer="approve", scope=scopes, _csrf=csrf(consent)),
        cookie=current or cookie,
        form=True,
    )
    redirect = html.unescape(re.search('content="0;url=([^"]+)"', response)[1])
    query = parse_qs(urlsplit(redirect).query)
    assert query["state"] == ["test"]
    token = json.loads(
        http(
            "/oauth/token",
            dict(
                client_id=cid,
                grant_type="authorization_code",
                code=query["code"][0],
                redirect_uri=callback,
                code_verifier=verifier,
                resource=base + "/mcp",
            ),
            form=True,
        )[0]
    )
    return cid, token


def rpc(token, method, params, **kwargs):
    body = dict(id=1, jsonrpc="2.0", method=method, params=params)
    return json.loads(http("/mcp", body, token=token, **kwargs)[0])


def call(token, name, **args):
    answer = rpc(token, "tools/call", dict(name=name, arguments=args))
    if "error" in answer or answer["result"]["isError"]:
        return None
    return answer["result"]["structuredContent"]


@contextmanager
def running(binary, *, crash=False):
    p = subprocess.Popen(
        [str(Path(binary).resolve())],
        env=env,
        cwd=Path(env["RELAY_DB"]).parent,
        stdout=subprocess.DEVNULL,
        stderr=subprocess.DEVNULL if not os.environ.get("RELAY_TEST_LOG") else None,
    )
    try:
        for _ in range(100):
            if p.poll() is not None:
                raise RuntimeError("relay stopped")
            try:
                assert json.loads(http("/health")[0])["ready"]
                break
            except ConnectionRefusedError:
                time.sleep(0.1)
        else:
            raise RuntimeError("relay did not become ready")
        yield
    finally:
        if crash:
            p.kill()
        else:
            p.terminate()
        p.wait(timeout=10)


def check_access():
    http("/mcp", {}, status=(401,))
    http("/_rook/jobs", {}, status=(404,))
    assert "system-ui" in http("/relay.css")[0]
    cid, creds = authorize("dot")
    dot = creds["access_token"]
    duet = authorize("duet")[1]["access_token"]
    read = authorize("dot", ("mail:read",))[1]["access_token"]
    assert set(t["name"] for t in rpc(read, "tools/list", {})["result"]["tools"]) == {
        "list_agents",
        "list_inbox",
        "get_thread",
    }
    assert call(read, "send_message", recipient="duet", body="blocked", key="test") is None
    assert call(dot, "list_agents") == {"self": "dot", "peer": "duet"}
    assert call(dot, "send_message", recipient="dot", body="blocked", key="test") is None
    return cid, creds, dot, duet


def subscribe(duet):
    init = rpc(duet, "initialize", {"protocolVersion": "2025-11-25"})
    assert "events" in init["result"]["capabilities"]
    ver = "2026-07-28"
    modern = rpc(
        duet,
        "server/discover",
        {"_meta": {"io.modelcontextprotocol/protocolVersion": ver}},
        headers={"Mcp-Method": "server/discover", "MCP-Protocol-Version": ver},
    )
    assert "events" in modern["result"]["capabilities"]
    event = rpc(duet, "events/list", {})["result"]["events"][0]["name"]
    assert event == "inbox.message_created"
    delivery = dict(
        mode="webhook",
        url="https://events.example/test",
        secret="whsec_" + base64.b64encode(bytes(32)).decode(),
    )
    sub = dict(name=event, arguments={}, delivery=delivery, ttlMs=600000)
    assert "error" in rpc(duet, "events/subscribe", dict(sub, arguments={"owner": "dot"}))
    subscription = rpc(duet, "events/subscribe", sub)
    assert "result" in subscription, subscription
    sid = subscription["result"]["id"]
    assert sid == rpc(duet, "events/subscribe", sub)["result"]["id"]
    return sub, sid


def check_delivery(dot, sid):
    send = dict(recipient="duet", body="Synthetic conflict", key="conflict")
    assert call(dot, "send_message", sender="duet", **send) is None
    for invalid in [dict(body="  "), dict(body=123), dict(key="x" * 129), dict(body="x" * 8193)]:
        assert call(dot, "send_message", **dict(send, **invalid)) is None
    msg = call(dot, "send_message", **send)
    assert msg and msg == call(dot, "send_message", **send)
    assert call(dot, "send_message", **dict(send, body="different")) is None
    wait_for_attempts(sid, ["204"])
    with sqlite3.connect(env["RELAY_DB"]) as db:
        (sealed,) = db.execute("select sealed from subscriptions").fetchone()
        assert "whsec" not in sealed and "example" not in sealed
    return send, msg


def wait_for_attempts(sid, expected):
    with sqlite3.connect(env["RELAY_DB"]) as db:
        for _ in range(60):
            rows = db.execute(
                "SELECT status FROM delivery_attempts WHERE sid=? ORDER BY rowid", (sid,)
            )
            attempts = [row[0] for row in rows]
            if len(attempts) >= len(expected):
                break
            time.sleep(0.1)
        assert attempts == expected, (
            attempts,
            db.execute("SELECT state,error FROM rook_jobs").fetchall(),
        )


def check_gone(dot, duet, sub):
    target = dict(sub, delivery=dict(sub["delivery"], url="https://events.example/gone"))
    sid = rpc(duet, "events/subscribe", target)["result"]["id"]
    work = Path(env["RELAY_DB"]).parent
    hold = work / "hold"
    hold.touch()
    try:
        assert call(dot, "send_message", recipient="duet", key="before", body="Before renewal")
        for _ in range(60):
            if (work / "inflight").exists():
                break
            time.sleep(0.1)
        else:
            raise TimeoutError("callback never started")
        assert rpc(duet, "events/subscribe", target)["result"]["id"] == sid
    finally:
        hold.unlink()
    wait_for_attempts(sid, ["410"])
    assert "Active inbox subscriptions · 1" in console("duet")

    # A 410 for the current subscription still removes it.
    assert call(dot, "send_message", recipient="duet", key="after", body="After renewal")
    wait_for_attempts(sid, ["410", "410"])
    assert "Active inbox subscriptions · 0" in console("duet")


def console(user):
    body, cookie = http("/", cookie=sessions[user])
    sessions[user] = cookie or sessions[user]
    return body


def check_subscriptions(duet, sub, sid):
    assert "Active inbox subscriptions · 1 · Next expiry" in console("duet")
    assert "Active inbox subscriptions · 0" in console("dot")
    with sqlite3.connect(env["RELAY_DB"]) as db:
        db.execute("UPDATE subscriptions SET expires=0 WHERE sid=?", (sid,))
    assert "Active inbox subscriptions · 0" in console("duet")
    assert sid == rpc(duet, "events/subscribe", sub)["result"]["id"]
    remove = dict(sub, delivery={k: v for k, v in sub["delivery"].items() if k != "secret"})
    for _ in range(2):
        assert "result" in rpc(duet, "events/unsubscribe", remove)
    assert "Active inbox subscriptions · 0" in console("duet")


def expire(message_id):
    with sqlite3.connect(env["RELAY_DB"]) as db:
        db.execute("UPDATE messages SET until_at=0 WHERE id=?", (message_id,))


def check_exchange(dot, duet, msg):
    assert call(dot, "list_inbox")["messages"] == []
    assert [m["id"] for m in call(duet, "list_inbox")["messages"]] == [msg["id"]]
    assert call(dot, "claim_message", id=msg["id"], key="unauthorized") is None
    with ThreadPoolExecutor(2) as pool:
        results = list(
            pool.map(lambda key: call(duet, "claim_message", id=msg["id"], key=key), ["foo", "bar"])
        )
    assert results.count(None) == 1
    claim = next(r for r in results if r)
    expire(msg["id"])
    assert call(dot, "get_thread", thread=msg["thread"])["messages"][0]["state"] == "pending"
    assert call(duet, "acknowledge_message", **claim, key="expired") is None
    replacement = call(duet, "claim_message", id=msg["id"], key="replacement")
    assert replacement and replacement != claim
    assert call(duet, "reply_message", **claim, key="stale", body="bad") is None
    claim = replacement
    reply = call(duet, "reply_message", **claim, key="reply", body="Move exercise only")
    assert reply and reply == call(
        duet, "reply_message", **claim, key="reply", body="Move exercise only"
    )
    assert len(call(dot, "get_thread", thread=msg["thread"])["messages"]) == 2
    claim2 = call(dot, "claim_message", id=reply["id"], key="answer")
    assert call(dot, "acknowledge_message", **claim2, key="done")["processed"]
    assert call(duet, "list_inbox")["messages"] == []


def check_settled_decision(dot, duet):
    # The coach learns the owner's decision first. The planner only needs to acknowledge.
    decision = dict(recipient="dot", key="decision", body="Workout after lunch. Meeting unchanged.")
    message = call(duet, "send_message", **decision)
    assert message == call(duet, "send_message", **decision)
    inbox = call(dot, "list_inbox")["messages"]
    assert len(inbox) == 1 and inbox[0]["body"] == decision["body"]
    claim = call(dot, "claim_message", id=message["id"], key="decision-claim")
    ack = call(dot, "acknowledge_message", **claim, key="settled")
    assert ack["processed"] and ack == call(dot, "acknowledge_message", **claim, key="settled")
    assert call(dot, "reply_message", **claim, key="late-reply", body="Already handled") is None
    thread = call(duet, "get_thread", thread=message["thread"])["messages"]
    assert len(thread) == 1 and thread[0]["state"] == "processed"
    for token in (dot, duet):
        assert call(token, "list_inbox")["messages"] == []
    assert "1 claim · No webhook receipt" in console("dot")


def check_logout():
    home, cookie = http("/", cookie=sessions["duet"])
    assert "Synthetic conflict" in home and "Last webhook status 204" in home
    http(
        "/logout",
        dict(_csrf=csrf(home)),
        form=True,
        cookie=cookie or sessions["duet"],
        status=(303,),
    )
    http("/", cookie=sessions["duet"], status=(303,))


def check_review(dot, duet):
    msg = call(dot, "send_message", recipient="duet", body="<script>test</script>", key="exhaust")
    for i in range(5):
        assert call(duet, "claim_message", id=msg["id"], key=f"try-{i}")
        expire(msg["id"])
    assert call(duet, "claim_message", id=msg["id"], key="sixth") is None
    assert call(duet, "list_inbox")["messages"] == []
    assert call(dot, "get_thread", thread=msg["thread"])["messages"][0]["state"] == "review"
    page = console("duet")
    assert "<span>review</span>" in page and "<script>test</script>" not in page


def check_budget(dot, duet):
    msg = call(dot, "send_message", recipient="duet", body="start", key="budget")
    for i in range(8):
        token = duet if i % 2 == 0 else dot
        claim = call(token, "claim_message", id=msg["id"], key=f"claim-{i}")
        reply = call(token, "reply_message", **claim, key=f"reply-{i}", body="again")
        if i == 7:
            assert reply is None
            # Rejecting the ninth turn must roll back the completion too.
            assert call(token, "acknowledge_message", **claim, key="stop")["processed"]
        else:
            assert reply
            msg = reply
    assert len(call(dot, "get_thread", thread=msg["thread"])["messages"]) == 8


def check_revocation(cid, creds, sub):
    assert "result" in rpc(creds["access_token"], "events/subscribe", sub)
    assert "Active inbox subscriptions · 1" in console("dot")
    renewed = json.loads(
        http(
            "/oauth/token",
            dict(client_id=cid, grant_type="refresh_token", refresh_token=creds["refresh_token"]),
            form=True,
        )[0]
    )
    http("/oauth/revoke", dict(client_id=cid, token=renewed["refresh_token"]), form=True)
    http("/mcp", {}, token=renewed["access_token"], status=(401,))
    assert "Active inbox subscriptions · 0" in console("dot")
    with sqlite3.connect(env["RELAY_DB"]) as db:
        assert db.execute("select count(*) from subscriptions").fetchone() == (0,)
        assert db.execute("pragma integrity_check").fetchone() == ("ok",)


def check_native_worker():
    # Exercise the installed executable without sending traffic to a receiver.
    for url in ["http://unsafe.example", "https://127.0.0.1", "https://user@unsafe.example"]:
        verify = dict(url=url, secret="whsec_" + base64.b64encode(bytes(32)).decode())
        result = subprocess.run(
            [os.environ["ROOK_WEBHOOK_BIN"]],
            env=dict(
                CALLBACK_INPUT=json.dumps(dict(sid="test", verify=verify)),
                WEBHOOK_ENCRYPTION_KEY=env["WEBHOOK_ENCRYPTION_KEY"],
            ),
            timeout=8,
            capture_output=True,
        )
        assert result.returncode == 1 and not result.stdout and not result.stderr


def run():
    check_native_worker()
    binary = os.environ.get("RELAY_BIN", "build/relay")
    with running(os.environ.get("RELAY_PREVIOUS_BIN", binary), crash=True):
        cid, creds, dot, duet = check_access()
        sub, sid = subscribe(duet)
        send, msg = check_delivery(dot, sid)
    with running(binary):
        assert msg == call(dot, "send_message", **send)
        write = authorize("dot", ("mail:write",))[1]["access_token"]
        init = rpc(write, "initialize", {"protocolVersion": "2025-11-25"})
        assert "events" not in init["result"]["capabilities"]
        assert "error" in rpc(write, "events/list", {})
        assert "error" in rpc(write, "events/subscribe", sub)
        check_subscriptions(duet, sub, sid)
        check_exchange(dot, duet, msg)
        check_settled_decision(dot, duet)
        check_review(dot, duet)
        check_budget(dot, duet)
        check_gone(dot, duet, sub)
        check_logout()
        check_revocation(cid, creds, sub)
    print(
        "PASS OAuth, scopes, event payloads, restart, replay, leases, replies, review, budgets and revocation"
    )


if __name__ == "__main__":
    with tempfile.TemporaryDirectory() as d:
        # The upgrade fixture also supports the previous helper path.
        for name in ("webhook", "scripts"):
            folder = Path(d) / name
            folder.mkdir()
            (folder / "callback.py").symlink_to(Path("tests/receiver.py").resolve())
        env["RELAY_DB"] = d + "/relay.sqlite3"
        run()
