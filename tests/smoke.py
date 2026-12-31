"""Exercise the built binary, OAuth and real SQLite. No external services."""

import base64
import hashlib
import hmac
import html
import json
import os
import re
import secrets
import shutil
import socket
import sqlite3
import subprocess
import tempfile
import time
from concurrent.futures import ThreadPoolExecutor
from contextlib import closing, contextmanager
from http.client import HTTPConnection
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from threading import Event, Thread
from urllib.parse import parse_qs, urlencode, urlsplit

with socket.socket() as sock:
    sock.bind(("127.0.0.1", 0))
    port = sock.getsockname()[1]
base = f"http://127.0.0.1:{port}"
env = dict(
    RELAY_LOCAL="1",
    ROOK_PORT=str(port),
    DOT_PASSWORD=secrets.token_hex(20),
    DUET_PASSWORD=secrets.token_hex(20),
    SECRET_KEY=secrets.token_hex(32),
    WEBHOOK_ENCRYPTION_KEY=secrets.token_hex(32),
    MESSAGE_ENCRYPTION_KEY=secrets.token_hex(32),
)


@contextmanager
def database():
    # A SQLite transaction alone leaves the connection open.
    with closing(sqlite3.connect(env["RELAY_DB"])) as db, db:
        yield db


def wait_for_rows(db, query, params=(), *, minimum=1):
    """Wait for the worker, keeping the last result and job state on timeout."""
    deadline = time.monotonic() + 6
    while True:
        rows = db.execute(query, params).fetchall()
        if len(rows) >= minimum:
            return rows
        if time.monotonic() >= deadline:
            jobs = db.execute("SELECT stage,state,error FROM rook_jobs").fetchall()
            raise AssertionError((query, rows, jobs))
        time.sleep(0.1)


def http(path, data=None, **options):
    body, headers = http_response(path, data, **options)
    return body, headers.get("Set-Cookie", "").split(";")[0]


def http_response(path, data=None, *, form=False, cookie="", token="", status=(200,), headers=None):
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
    return body, res.headers


def csrf(body):
    return re.search('name="_csrf" value="([^"]+)"', body)[1]


sessions = {}


def authorization_request():
    callback = "https://agent.example/callback"
    cid = json.loads(
        http(
            "/oauth/register",
            dict(client_name="Test", redirect_uris=[callback], token_endpoint_auth_method="none"),
            status=(201,),
        )[0]
    )["client_id"]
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
    return target, cid, callback, verifier


def authorize(user, scopes=("mail:read", "mail:write"), *, browser="", agent="", enrollment="",
              status=200, swap=False, exchange=True):
    target, cid, callback, verifier = authorization_request()
    cookie = browser
    if not browser:
        login, cookie = http("/login")
        _, cookie = http(
            "/login",
            dict(username=user, password=env[user.upper() + "_PASSWORD"], _csrf=csrf(login)),
            form=True,
            cookie=cookie,
            status=(302, 303),
        )
        sessions[user] = cookie
    consent, current = http(target, cookie=cookie)
    assert f"You are signed in as {user}." in consent
    assert "Access goes to agent.example." in consent
    assert all(f'value="{scope}"' in consent for scope in scopes)
    assert 'value="deny"' in consent
    answer = dict(answer="approve", scope=scopes, _csrf=csrf(consent))
    if agent:
        if status == 200:
            assert 'value="enroll"' in consent and f'value="{agent}"' in consent
        answer.update(answer="enroll", agent=agent, enrollment=enrollment)
    response, _ = http(
        target + ("&swap=1" if swap else ""), answer,
        cookie=current or cookie, form=True, status=(status,),
    )
    if status != 200:
        return
    redirect = html.unescape(re.search('content="0;url=([^"]+)"', response)[1])
    query = parse_qs(urlsplit(redirect).query)
    assert query["state"] == ["test"]
    params = dict(
        client_id=cid, grant_type="authorization_code", code=query["code"][0],
        redirect_uri=callback, code_verifier=verifier, resource=base + "/mcp",
    )
    if not exchange:
        return params
    return cid, json.loads(http("/oauth/token", params, form=True)[0])


def rpc(token, method, params, **kwargs):
    body = dict(id=1, jsonrpc="2.0", method=method, params=params)
    return json.loads(http("/mcp", body, token=token, **kwargs)[0])


def call(token, name, **args):
    answer = rpc(token, "tools/call", dict(name=name, arguments=args))
    if "error" in answer or answer["result"]["isError"]:
        return None
    return answer["result"]["structuredContent"]


@contextmanager
def running(binary, *, crash=False, **settings):
    p = subprocess.Popen(
        [str(Path(binary).resolve())],
        env=env | settings,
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


def original_pair(owner):
    peer = {"dot": "duet", "duet": "dot"}[owner]
    return dict(self=owner, peer=peer, peers=[dict(id=peer, name=peer.title(), capabilities="")])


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
    # This helper also runs against releases that predate the peers array.
    identity = call(dot, "list_agents")
    assert (identity["self"], identity["peer"]) == ("dot", "duet")
    assert call(dot, "send_message", recipient="dot", body="blocked", key="test") is None
    return cid, creds, dot, duet


def check_owner_setup(dot):
    """Access tokens and a single correct mailbox password grant no owner access."""
    http("/account", token=dot, status=(303,))
    page, cookie = http("/account/login")
    assert "Set up your passkey" in page and "/passkeys.js" in page
    form = dict(_csrf=csrf(page), _kind="setup", dot=env["DOT_PASSWORD"], duet="wrong")
    for path, fields in [
        ("/account/change", dict(action="switch", saved="yes")),
        ("/account/challenge", dict(_target="/security")),
        ("/account/begin", dict(_kind="login")),
        ("/account/begin", dict(_kind="recover", code="invalid")),
        ("/account/begin", form),
    ]:
        http(path, dict({"_csrf": form["_csrf"]}, **fields), form=True, cookie=cookie, status=(403,))
    form.update(duet=env["DUET_PASSWORD"])
    first = json.loads(http("/account/begin", form, form=True, cookie=cookie)[0])
    assert first["publicKey"]["rp"]["id"] == "localhost"
    fake = dict(_csrf=form["_csrf"], _ceremony=first["ceremony"], _assertion="{}")
    http("/account/verify", fake, form=True, cookie=cookie, status=(403,))
    http("/account/attest", fake, form=True, cookie=cookie, status=(403,))
    with database() as db:
        assert db.execute("SELECT mode FROM organization").fetchone() == ("setup",)
        assert db.execute("SELECT count(*) FROM owner_passkeys").fetchone() == (0,)
        assert db.execute("SELECT count(*) FROM owner_recovery").fetchone() == (0,)
        assert db.execute("SELECT count(*) FROM organization_agents").fetchone() == (2,)


def check_mailbox_contract(binary):
    """Freeze the existing MCP contract without requiring a third login."""
    with running(binary):
        resource = json.loads(http("/.well-known/oauth-protected-resource/mcp")[0])
        assert resource["resource"] == base + "/mcp"
        assert resource["authorization_servers"] == [base]
        metadata = json.loads(http("/.well-known/oauth-authorization-server")[0])
        assert metadata["registration_endpoint"] == base + "/oauth/register"
        assert "S256" in metadata["code_challenge_methods_supported"]
        assert "none" in metadata["token_endpoint_auth_methods_supported"]

        dot = authorize("dot")[1]["access_token"]
        duet = authorize("duet")[1]["access_token"]
        check_owner_setup(dot)
        fields = {
            "list_agents": set(),
            "list_inbox": set(),
            "get_thread": {"thread"},
            "send_message": {"recipient", "body", "key"},
            "claim_message": {"id", "key"},
            "reply_message": {"id", "lease", "body", "key"},
            "acknowledge_message": {"id", "lease", "key"},
        }
        for token, owner in [(dot, "dot"), (duet, "duet")]:
            assert call(token, "list_agents") == original_pair(owner)
            assert call(token, "list_agents", owner="third") is None
            tools = {t["name"]: t for t in rpc(token, "tools/list", {})["result"]["tools"]}
            for name, names in fields.items():
                schema = tools[name]["inputSchema"]
                assert set(schema["required"]) == set(schema["properties"]) == names
                assert schema["additionalProperties"] is False
                assert tools[name]["annotations"]["readOnlyHint"] == ("key" not in names)

        send = dict(recipient="duet", body="Synthetic summary", key="boundary")
        for override in (dict(sender="duet"), dict(recipient="third"), dict(body=42),
                         dict(body=" "), dict(body="x" * 8193), dict(key="x" * 129)):
            assert call(dot, "send_message", **(send | override)) is None
        assert call(duet, "list_inbox")["messages"] == []
        assert call(dot, "send_message", **send)
        assert call(duet, "list_inbox")["messages"][0]["sender"] == "dot"

        # A redacted envelope lets us test a nonparticipant read on the real
        # schema, without inventing credentials or bypassing vault encryption.
        with database() as db:
            db.execute(
                "INSERT INTO messages(id,thread,sender,recipient,body,state,processed_at,redacted_at) "
                "VALUES('private','private','third','duet','','processed',"
                "unixepoch('now','-31 days'),unixepoch())"
            )
        assert call(duet, "get_thread", thread="private")["messages"][0]["id"] == "private"
        assert call(dot, "get_thread", thread="private") == {"messages": []}


def check_directory(binary):
    """A full listing can span multiple list_peers pages. Only outbound routes count."""
    with running(binary):
        dot = authorize("dot", ("mail:read",))[1]["access_token"]
        duet = authorize("duet")[1]["access_token"]
        write = authorize("dot", ("mail:write",))[1]["access_token"]
        assert call(write, "list_agents") is None
        ids = [f"test-{i:02}" for i in range(21)]
        with database() as db:
            db.executemany(
                "INSERT INTO agents(id,name,provider,transport,status) VALUES(?,?,'Custom','poll','active')",
                [(agent, agent) for agent in reversed(ids)],
            )
            db.executemany("INSERT INTO agent_routes VALUES('dot',?)", [(agent,) for agent in ids])
        expected = original_pair("dot")
        expected["peers"].extend(dict(id=agent, name=agent, capabilities="") for agent in ids)
        assert call(dot, "list_agents") == expected
        assert call(duet, "list_agents") == original_pair("duet")
        first = call(dot, "list_peers", after="-")
        assert first == dict(peers=expected["peers"][:20], more=True)
        last = call(dot, "list_peers", after=first["peers"][-1]["id"])
        assert last == dict(peers=expected["peers"][20:], more=False)
        # The original partner field identifies a pairing even after permission is removed.
        with database() as db:
            db.execute("DELETE FROM agent_routes WHERE sender='duet'")
        assert call(duet, "list_agents") == dict(self="duet", peer="dot", peers=[])
        assert call(duet, "send_message", recipient="dot", key="denied", body="Blocked") is None
        with database() as db:
            assert db.execute(
                "SELECT operation,count(*) FROM relay_events WHERE event_type='permission.granted' "
                "AND actor='dot' AND operation IN ('list_agents','list_peers') GROUP BY operation ORDER BY operation"
            ).fetchall() == [("list_agents", 1), ("list_peers", 2)]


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
    wrong = dict(sub, delivery=dict(delivery, url="https://events.example/reject"))
    assert rpc(duet, "events/subscribe", wrong)["error"]["code"] == -32015
    assert "Active inbox subscriptions · 0" in console("duet")
    with database() as db:
        assert db.execute("SELECT count(*) FROM subscriptions").fetchone() == (0,)
    subscription = rpc(duet, "events/subscribe", sub)
    assert "result" in subscription, subscription
    sid = subscription["result"]["id"]
    delivery["secret"] = "whsec_" + base64.b64encode(bytes([1]) * 32).decode()
    assert sid == rpc(duet, "events/subscribe", sub)["result"]["id"]
    # Repeating a renewal must preserve both signatures during rotation.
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
    with database() as db:
        (sealed,) = db.execute("select sealed from subscriptions").fetchone()
        assert "whsec" not in sealed and "example" not in sealed
    return send, msg


def wait_for_attempts(sid, expected):
    with database() as db:
        rows = wait_for_rows(
            db, "SELECT status FROM delivery_attempts WHERE sid=? ORDER BY rowid",
            (sid,), minimum=len(expected),
        )
        assert [row[0] for row in rows] == expected, rows


@contextmanager
def pause_callback(kind):
    """Hold one HTTP response while the relay processes another request."""
    started, resume = Event(), Event()
    Receiver.pause = kind, started, resume
    try:
        yield started
    finally:
        Receiver.pause = None
        resume.set()


def check_gone(dot, duet, sub):
    target = dict(sub, delivery=dict(sub["delivery"], url="https://events.example/gone"))
    sid = rpc(duet, "events/subscribe", target)["result"]["id"]
    with pause_callback("gone") as started:
        assert call(dot, "send_message", recipient="duet", key="before", body="Before renewal")
        assert started.wait(timeout=6), "callback never started"
        assert rpc(duet, "events/subscribe", target)["result"]["id"] == sid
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
    with database() as db:
        db.execute("UPDATE subscriptions SET expires=0 WHERE sid=?", (sid,))
    assert "Active inbox subscriptions · 0" in console("duet")
    assert sid == rpc(duet, "events/subscribe", sub)["result"]["id"]
    remove = dict(sub, delivery={k: v for k, v in sub["delivery"].items() if k != "secret"})

    def race(method, params, active):
        with pause_callback("verification") as started:
            pending = pool.submit(rpc, duet, "events/subscribe", sub)
            assert started.wait(timeout=6), "verification never started"
            assert f"Active inbox subscriptions · {active}" in console("duet")
            assert "result" in rpc(duet, method, params)
        assert pending.result()["error"]["code"] == -32603

    with ThreadPoolExecutor(1) as pool:
        race("events/subscribe", sub, active=1)  # A newer renewal wins.
        race("events/unsubscribe", remove, active=1)  # Cancel a renewal.
        race("events/unsubscribe", remove, active=0)  # Cancel a first registration.
    assert "Active inbox subscriptions · 0" in console("duet")
    assert "result" in rpc(duet, "events/unsubscribe", remove)
    assert "Active inbox subscriptions · 0" in console("duet")


def expire(message_id):
    with database() as db:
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
    assert [m["id"] for m in call(duet, "list_inbox")["messages"]] == [msg["id"]]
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


def check_disconnect_and_logout(duet):
    home = console("duet")
    assert "Synthetic conflict" in home and "Last webhook status 204" in home
    grant = re.search('name="id" value="([^"]+)"', home)[1]

    def disconnect(user):
        http(
            "/agents/disconnect", dict(id=grant, _csrf=csrf(console(user))),
            form=True, cookie=sessions[user], status=(303,),
        )

    disconnect("dot")
    assert call(duet, "list_agents")["self"] == "duet"
    disconnect("duet")
    http("/mcp", {}, token=duet, status=(401,))
    http(
        "/logout",
        dict(_csrf=csrf(console("duet"))),
        form=True,
        cookie=sessions["duet"],
        status=(303,),
    )
    for path in ("/", "/security", "/oauth/authorize"):
        http(path, cookie=sessions["duet"], status=(303,))


def check_review(dot, duet):
    msg = call(dot, "send_message", recipient="duet", body="<script>test</script>", key="exhaust")
    for i in range(5):
        assert call(duet, "claim_message", id=msg["id"], key=f"try-{i}")
        expire(msg["id"])
    assert call(duet, "claim_message", id=msg["id"], key="sixth") is None
    assert call(duet, "list_inbox")["messages"] == []
    assert call(dot, "get_thread", thread=msg["thread"])["messages"][0]["state"] == "review"
    page = console("duet")
    assert '<span class="badge review">review</span>' in page
    assert "&lt;script&gt;test&lt;/script&gt;" in page and "<script>test</script>" not in page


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
    # A subscription may never promise delivery beyond the OAuth grant.
    with database() as db:
        deadline = db.execute(
            "UPDATE rook_oauth_connections SET expires=unixepoch()+120 WHERE client=? "
            "RETURNING strftime('%Y-%m-%dT%H:%M:%SZ',expires,'unixepoch')",
            (cid,),
        ).fetchone()[0]
    registered = rpc(creds["access_token"], "events/subscribe", sub)["result"]
    assert registered["refreshBefore"] == deadline
    assert "Active inbox subscriptions · 1" in console("dot")
    renewed = json.loads(
        http(
            "/oauth/token",
            dict(client_id=cid, grant_type="refresh_token", refresh_token=creds["refresh_token"]),
            form=True,
        )[0]
    )
    http("/mcp", {}, token=creds["access_token"], status=(401,))
    assert call(renewed["access_token"], "list_agents")["self"] == "dot"
    http("/oauth/revoke", dict(client_id=cid, token=renewed["refresh_token"]), form=True)
    http("/mcp", {}, token=renewed["access_token"], status=(401,))
    assert "Active inbox subscriptions · 0" in console("dot")
    with database() as db:
        assert db.execute("select count(*) from subscriptions").fetchone() == (0,)
        assert db.execute("pragma integrity_check").fetchone() == ("ok",)


class Receiver(BaseHTTPRequestHandler):
    """Only the test build routes callbacks to this loopback listener."""

    pause = None
    retry_once = False

    def wait_if_paused(self, kind):
        pause = self.pause
        if pause and pause[0] == kind:
            Receiver.pause = None
            _, started, resume = pause
            started.set()
            assert resume.wait(timeout=8), "test did not release the callback"

    def log_message(self, *_):
        pass

    def do_POST(self):
        assert self.headers.get_all("Content-Type") == ["application/json"]
        data = self.rfile.read(int(self.headers["Content-Length"]))
        obj = json.loads(data)
        event = self.headers["webhook-id"]
        stamp = self.headers["webhook-timestamp"]
        sid = self.headers["X-MCP-Subscription-Id"]
        assert len(sid) == 64 and abs(time.time() - int(stamp)) < 60

        def signature(key):
            digest = hmac.digest(key, f"{event}.{stamp}.".encode() + data, "sha256")
            return "v1," + base64.b64encode(digest).decode()

        signed = self.headers["webhook-signature"]
        old, new = signature(bytes(32)), signature(bytes([1]) * 32)
        if obj.get("type") == "verification":
            assert signed in (old, new)
            self.wait_if_paused("verification")
            self.send_response(200)
            self.end_headers()
            answer = "wrong" if self.path == "/reject" else obj["challenge"]
            self.wfile.write(json.dumps({"challenge": answer}).encode())
            return

        assert obj["name"] == "inbox.message_created" and obj["timestamp"].endswith("Z")
        assert set(obj) == {"name", "eventId", "timestamp", "data"}
        assert set(obj["data"]) == {"message_id"}
        assert event == obj["eventId"] == f'evt_{obj["data"]["message_id"]}_{sid}'
        self.wait_if_paused("delivery")
        if self.path == "/gone":
            assert signed == new
            self.wait_if_paused("gone")
            self.send_response(410)
        else:
            assert self.path == "/test" and signed == f"{new} {old}"
            self.send_response(503 if Receiver.retry_once else 204)
            Receiver.retry_once = False
        self.end_headers()


def build_fixture(work):
    # Leave the cache and production binary intact. Replace just the network
    # effect. Signing, encryption, storage and job execution all run unchanged.
    url = re.search(r'pf: platform "([^"]+)"', Path("main.roc").read_text())[1]
    cache = Path(os.environ.get("XDG_CACHE_HOME", Path.home() / ".cache"))
    platform = cache / "roc/packages" / Path(url).name.removesuffix(".tar.zst")
    fixture = work / "platform"
    shutil.copytree(platform, fixture)
    shutil.copy("tests/PublicClient.roc", fixture)
    binary = work / "smoke"
    subprocess.run(
        ["roc", "build", "--opt=dev", "--replace-dep", url, fixture / "main.roc",
         f"--output={binary}", "main.roc"],
        check=True,
    )
    return binary


def check_unsafe_destinations(duet):
    for url in ["https://127.0.0.1", "https://user@unsafe.example", "https://localhost/test"]:
        delivery = dict(mode="webhook", url=url, secret="whsec_" + base64.b64encode(bytes(32)).decode())
        sub = dict(name="inbox.message_created", arguments={}, delivery=delivery)
        assert rpc(duet, "events/subscribe", sub)["error"]["code"] == -32015
    assert "Active inbox subscriptions · 0" in console("duet")


def age_exchange(root, child):
    with database() as db:
        # On v6 the child and the terminal receipt are the completion clocks.
        then = db.execute("SELECT unixepoch('now','-31 days')").fetchone()[0]
        db.execute("UPDATE messages SET created=?", (then - 86400,))
        db.execute("UPDATE messages SET created=? WHERE id=?", (then, child["id"]))
        db.execute("UPDATE receipts SET created=? WHERE key='done'", (then + 60,))
        legacy = db.execute("SELECT max(version) FROM rook_migrations").fetchone()[0] < 7
        if legacy:
            db.execute(
                "INSERT INTO messages(id,thread,sender,recipient,body,state,created) "
                "VALUES('legacy','legacy','dot','duet','Unknown completion','processed',?)",
                (then - 86400,),
            )
            db.execute(
                "INSERT INTO receipts(actor,op,key,fingerprint,result,created) "
                "VALUES('duet','acknowledge_message','invalid','test',?,?)",
                (json.dumps(dict(id="legacy", processed=False)), then),
            )
        else:
            db.execute("UPDATE messages SET processed_at=? WHERE id=?", (then, root["id"]))
            db.execute("UPDATE messages SET processed_at=? WHERE id=?", (then + 60, child["id"]))
        db.execute(
            "INSERT INTO delivery_attempts(event,sid,status) VALUES(?,'test','204')",
            (f"evt_{root['id']}_test",),
        )
        receipts = db.execute("SELECT * FROM receipts ORDER BY rowid").fetchall()
        return then, receipts, legacy


def check_retention(previous, binary):
    """Age an exchange across an upgrade, then exercise the live runner."""
    send = dict(recipient="duet", key="send", body="Synthetic request")
    with running(previous, crash=True):
        dot = authorize("dot")[1]["access_token"]
        duet = authorize("duet")[1]["access_token"]
        root = call(dot, "send_message", **send)
        claim = call(duet, "claim_message", id=root["id"], key="claim")
        reply = dict(**claim, key="reply", body="Synthetic answer")
        child = call(duet, "reply_message", **reply)
        answer = call(dot, "claim_message", id=child["id"], key="answer")
        ack = call(dot, "acknowledge_message", **answer, key="done")
        late = call(dot, "send_message", recipient="duet", key="late", body="Long wait")
        assert ack["processed"] and late

    then, receipts, legacy = age_exchange(root, child)
    with running(binary), database() as db:
        assert db.execute(
            "SELECT id,parent,body,processed_at,redacted_at IS NOT NULL,attempts "
            "FROM messages WHERE thread=? ORDER BY rowid", (root["thread"],)
        ).fetchall() == [
            (root["id"], None, "", then, 1, 1),
            (child["id"], root["id"], "", then + 60, 1, 1),
        ]
        assert db.execute(
            "SELECT body NOT IN ('','Long wait'),processed_at,redacted_at FROM messages WHERE id=?",
            (late["id"],),
        ).fetchone() == (1, None, None)
        assert call(dot, "send_message", **send) == root
        assert call(duet, "claim_message", id=root["id"], key="claim") == claim
        assert call(duet, "reply_message", **reply) == child
        assert call(dot, "acknowledge_message", **answer, key="done") == ack
        assert call(dot, "send_message", **dict(send, body="changed")) is None
        assert call(duet, "reply_message", **dict(reply, body="changed")) is None
        assert db.execute("SELECT * FROM receipts ORDER BY rowid").fetchall() == receipts
        thread = call(duet, "get_thread", thread=root["thread"])["messages"]
        assert [(m["id"], m["state"], m["body"]) for m in thread] == [
            (root["id"], "processed", ""), (child["id"], "processed", "")
        ]
        page = console("dot")
        assert "Last webhook status 204" in page and "Body removed after 30 days" in page
        assert "Synthetic request" not in page and "Synthetic answer" not in page

        check_live_retention(db, dot, duet, late)
        assert db.execute(
            "SELECT count(*) FROM relay_events WHERE event_type='message.redacted' AND message_id=?",
            (late["id"],),
        ).fetchone() == (1,)
        if legacy:
            assert db.execute(
                "SELECT body NOT IN ('','Unknown completion'),processed_at,retention_fallback_at>=unixepoch()-60,redacted_at "
                "FROM messages WHERE id='legacy'"
            ).fetchone() == (1, None, 1, None)


def check_live_retention(db, dot, duet, late):
    # A long wait before completion must not shorten the retention window.
    claim = call(duet, "claim_message", id=late["id"], key="late-claim")
    assert call(duet, "acknowledge_message", **claim, key="late-ack")["processed"]
    assert db.execute(
        "SELECT processed_at>=unixepoch()-60 FROM messages WHERE id=?", (late["id"],)
    ).fetchone() == (1,)
    assert "Long wait" in console("duet")
    # Give the previous sweep a distinct timestamp even on fast test runs.
    earlier = db.execute("SELECT unixepoch()-600").fetchone()[0]
    db.execute("UPDATE messages SET redacted_at=? WHERE redacted_at IS NOT NULL", (earlier,))
    db.commit()
    for state in ("pending", "claimed", "review"):
        msg = call(dot, "send_message", recipient="duet", key=state, body="Still needed")
        db.execute(
            "UPDATE messages SET state=?,created=unixepoch('now','-60 days') WHERE id=?",
            (state, msg["id"]),
        )
        db.commit()
    db.execute(
        "UPDATE messages SET processed_at=unixepoch('now','-30 days') WHERE id=?", (late["id"],)
    )
    db.commit()
    assert call(dot, "get_thread", thread=late["thread"])["messages"][0]["body"] == ""
    assert "Long wait" not in console("duet")

    # Reopen the current schedule slot and wake the real worker without a 15-minute wait.
    db.execute("DELETE FROM rook_jobs WHERE stage='retention'")
    db.commit()
    assert call(dot, "send_message", recipient="duet", key="wake", body="Still needed")
    wait_for_rows(db, "SELECT 1 FROM rook_jobs WHERE stage='retention' AND state='complete'")
    assert db.execute(
        "SELECT body,redacted_at> ? FROM messages WHERE id=?", (earlier, late["id"])
    ).fetchone() == ("", 1)
    assert db.execute(
        "SELECT body NOT IN ('','Still needed'),redacted_at FROM messages WHERE state!='processed'"
    ).fetchall() == [(1, None)] * 4
    assert console("duet").count("Still needed") == 4
    assert db.execute(
        "SELECT count(*) FROM messages WHERE body='' AND redacted_at=?", (earlier,)
    ).fetchone() == (2,)


def expect_start_failure(binary, **settings):
    config = env | settings
    result = subprocess.run([str(Path(binary).resolve())], env=config, capture_output=True, timeout=10)
    assert result.returncode != 0
    for name, value in config.items():
        if value and ("PASSWORD" in name or "KEY" in name):
            assert value.encode() not in result.stderr + result.stdout


def check_encryption(previous, binary):
    request = dict(recipient="duet", key="original", body="Private fixture 🔒")
    with running(previous, crash=True, MESSAGE_ENCRYPTION_KEY=""):
        dot = authorize("dot")[1]["access_token"]
        duet = authorize("duet")[1]["access_token"]
        root = call(dot, "send_message", **request)

    # Interrupt the migration after the body writes but before the key commits.
    with database() as db:
        if db.execute("SELECT max(version) FROM rook_migrations").fetchone()[0] < 8:
            db.execute(
                "CREATE TRIGGER interrupt_migration AFTER UPDATE OF body ON messages "
                "BEGIN SELECT RAISE(ABORT,'synthetic interruption'); END"
            )
            db.commit()
            expect_start_failure(binary, MESSAGE_ENCRYPTION_KEY="")
            assert db.execute("SELECT body FROM messages").fetchone() == (request["body"],)
            assert db.execute("SELECT mode,wrapped FROM message_key").fetchone() == ("new", "")
            db.execute("DROP TRIGGER interrupt_migration")

    def read_key():
        with database() as db:
            return db.execute("SELECT mode,wrapped FROM message_key").fetchone()

    with running(binary, MESSAGE_ENCRYPTION_KEY=""):
        assert read_key()[0] == "bootstrap"
        assert call(duet, "list_inbox")["messages"][0]["body"] == request["body"]
        assert call(dot, "send_message", **request) == root
        other = call(dot, "send_message", **dict(request, key="duplicate-text"))
        with database() as db:
            bodies = dict(db.execute("SELECT id,body FROM messages"))
            assert len(set(bodies.values())) == 2
            assert all(request["body"] not in text for text in bodies.values())
            db.execute("UPDATE messages SET body=? WHERE id=?", (bodies[root["id"]], other["id"]))
            db.commit()
            assert call(duet, "get_thread", thread=other["thread"]) is None
            db.execute("UPDATE messages SET body=? WHERE id=?", (bodies[other["id"]], other["id"]))

    # While still on bootstrap any valid independent key would work. This
    # isolates the reuse check from the later wrong-key authentication check.
    webhook = env["WEBHOOK_ENCRYPTION_KEY"]
    bootstrap = read_key()
    for invalid in ("not-a-valid-wrapping-key", webhook, webhook.upper()):
        expect_start_failure(binary, MESSAGE_ENCRYPTION_KEY=invalid)
        assert read_key() == bootstrap

    original = env["MESSAGE_ENCRYPTION_KEY"]
    with running(binary):
        mode, wrapped = read_key()
        assert mode == "dedicated"
        assert call(dot, "get_thread", thread=root["thread"])["messages"][0]["body"] == request["body"]

    for invalid in ("", secrets.token_hex(32)):
        expect_start_failure(binary, MESSAGE_ENCRYPTION_KEY=invalid)
        assert read_key() == (mode, wrapped)

    rotated = secrets.token_hex(32)
    with running(binary, MESSAGE_ENCRYPTION_KEY=rotated, MESSAGE_ENCRYPTION_KEY_PREVIOUS=original):
        new_mode, rewrapped = read_key()
        assert new_mode == "dedicated" and rewrapped != wrapped
    with running(binary, MESSAGE_ENCRYPTION_KEY=rotated), database() as db:
        assert read_key() == (new_mode, rewrapped)
        assert dict(db.execute("SELECT id,body FROM messages")) == bodies
        assert call(duet, "list_inbox")["messages"][0]["body"] == request["body"]


def control(user, action, *, password=None, status=303):
    page, cookie = http("/security", cookie=sessions[user])
    sessions[user] = cookie or sessions[user]
    peer = {"dot": "duet", "duet": "dot"}[user]
    assert f"Confirm with the {peer} mailbox password" in page
    if password is None:
        password = env[peer.upper() + "_PASSWORD"]
    http(
        "/security",
        dict(_csrf=csrf(page), password=password, action=action),
        cookie=sessions[user], form=True, status=(status,),
    )


def check_controls(fixture):
    send = dict(recipient="duet", key="queued", body="Private fixture")
    with running(fixture, crash=True):
        cid, creds = authorize("dot")
        dot = creds["access_token"]
        duet = authorize("duet")[1]["access_token"]
        sub, sid = subscribe(duet)
        http("/security", token=dot, status=(303,))
        http("/security", dict(action="revoke-all"), form=True, cookie=sessions["dot"], status=(403,))
        control("dot", "revoke-all", password=env["DOT_PASSWORD"], status=403)
        assert "failed password verification" in console("dot")
        control("dot", "unknown", status=400)
        control("dot", "suspend-duet")
        assert "Relay restrictions are active" in console("duet")
        http("/mcp", {}, token=duet, status=(403,))
        assert call(dot, "list_agents") == original_pair("dot")
        queued = call(dot, "send_message", **send)
        assert queued
        with database() as db:
            wait_for_deferred_job(db)
        # A previously started verification must not activate a subscription after pause.
        with ThreadPoolExecutor(1) as pool:
            with pause_callback("verification") as started:
                pending = pool.submit(rpc, dot, "events/subscribe", sub)
                assert started.wait(timeout=6)
                control("duet", "pause-webhooks")
            assert "error" in pending.result()
            assert "Active inbox subscriptions · 0" in console("dot")
        control("dot", "read-only")

    with running(fixture), database() as db:
        http("/mcp", {}, token=duet, status=(403,))
        page = http("/security", cookie=sessions["dot"])[0]
        assert "Duet is suspended" in page and "verification-failed" in page
        assert "Private fixture" not in page
        control("dot", "resume-duet")
        assert call(duet, "list_inbox")["messages"][0]["id"] == queued["id"]
        assert call(duet, "claim_message", id=queued["id"], key="claim") is None
        assert call(dot, "send_message", **dict(send, key="blocked")) is None
        control("dot", "read-write")
        assert "error" in rpc(dot, "events/subscribe", sub)
        # Make the deferred notification due and wake the worker while still paused.
        db.execute("UPDATE rook_jobs SET available=0 WHERE stage='notify'")
        db.commit()
        assert call(dot, "send_message", **send) == queued
        wait_for_deferred_job(db)
        control("duet", "resume-webhooks")
        db.execute("UPDATE rook_jobs SET available=0 WHERE stage='notify'")
        db.commit()
        assert call(dot, "send_message", **send) == queued
        wait_for_attempts(sid, ["204"])
        assert "Relay restrictions are active" not in console("duet")
        db.executemany(
            "INSERT INTO delivery_attempts(event,sid,status) VALUES(?,?,'timeout')",
            [(f"timeout-{i}", sid) for i in range(3)],
        )
        db.commit()
        assert "three webhook attempts failed" in console("dot")
        control("duet", "suspend-dot")
        http("/mcp", {}, token=dot, status=(403,))
        control("duet", "revoke-all")
        for name, token in [("dot", dot), ("duet", duet)]:
            http("/mcp", {}, token=token, status=(401,))
            http("/", cookie=sessions[name], status=(303,))
        http(
            "/oauth/token", dict(client_id=cid, grant_type="refresh_token",
                                 refresh_token=creds["refresh_token"]), form=True, status=(400,),
        )
        for table in ("rook_sessions", "rook_oauth_codes", "rook_oauth_connections",
                      "rook_oauth_replaced", "subscriptions"):
            assert db.execute(f"SELECT count(*) FROM {table}").fetchone() == (0,)
        assert db.execute("SELECT count(*) FROM receipts").fetchone() == (1,)
        assert db.execute("SELECT actor,action FROM security_events ORDER BY id DESC LIMIT 1").fetchone() == ("duet", "revoke-all")


def wait_for_deferred_job(db):
    wait_for_rows(
        db, "SELECT 1 FROM rook_jobs WHERE stage='notify' AND state='pending' "
        "AND available>(unixepoch()+30)*1000",
    )
    assert db.execute("SELECT count(*) FROM delivery_attempts").fetchone() == (0,)


def check_branding(page):
    head = page.split("</head>")[0]
    assert 'rel="icon" href="/favicon.svg" type="image/svg+xml"' in head
    assert 'rel="apple-touch-icon" href="/apple-touch-icon.png"' in head
    assert 'property="og:title" content="Agent Relay"' in head
    assert f'property="og:url" content="{base}/"' in head
    assert f'property="og:image" content="{base}/relay-og.png"' in head
    assert 'property="og:image:width" content="1200"' in head
    assert 'property="og:image:height" content="630"' in head
    assert 'name="twitter:card" content="summary_large_image"' in head
    assert f'name="twitter:image" content="{base}/relay-og.png"' in head


def check_assets():
    css = http("/relay.css")[0]
    assert "@font-face" in css and "https://" not in css
    check_branding(http("/account/login")[0])
    favicon = http("/favicon.svg")[0]
    assert http("/relay.svg")[0] == favicon
    assert "(prefers-color-scheme: light)" in favicon and "currentColor" not in favicon
    script, headers = http_response("/htmx-2.0.11.min.js")
    assert headers["Content-Type"].startswith("text/javascript")
    assert "immutable" in headers["Cache-Control"]
    assert hashlib.sha256(script.encode()).hexdigest() == "d6fdc75f204e6bdefa99b69bf1e6d4ac69b8a364f77929f45c13476b4000f717"
    assets = {
        "geist.woff2": "font/woff2",
        "geist-mono.woff2": "font/woff2",
        "favicon.svg": "image/svg+xml",
        "relay-light.svg": "image/svg+xml",
        "relay-dark.svg": "image/svg+xml",
        "apple-touch-icon.png": "image/png",
        "favicon.ico": "image/x-icon",
        "relay-og.png": "image/png",
    }
    for name, mime in assets.items():
        with closing(HTTPConnection("127.0.0.1", port, timeout=10)) as client:
            client.request("GET", f"/{name}")
            response = client.getresponse()
            assert response.status == 200 and response.getheader("Content-Type") == mime
            data = response.read()
            assert data == Path("assets", name).read_bytes()
            if mime == "image/png":
                assert data.startswith(b"\x89PNG\r\n\x1a\n")
                size = (int.from_bytes(data[16:20], "big"), int.from_bytes(data[20:24], "big"))
                assert size == ((1200, 630) if name == "relay-og.png" else (180, 180))


HX = {"HX-Request": "true", "HX-Boosted": "true"}
LIVE = {"HX-Request": "true", "HX-Target": "results"}


def check_fragments(cookie, elevated, detail):
    # Request headers can select HTML, never confer identity or elevation.
    for path in ("/manage", "/manage/agents", detail):
        body, headers = http_response(path, headers=LIVE, status=(204,))
        assert not body and headers["HX-Redirect"].startswith("/login?")
        body, headers = http_response(path, headers=LIVE, cookie=cookie, status=(204,))
        assert not body and headers["HX-Redirect"] == "/manage"

    page, headers = http_response("/manage", cookie=elevated)
    check_branding(page)
    assert 'src="/htmx-2.0.11.min.js"' in page and 'hx-history="false"' in page
    assert 'hx-trigger="relay-update"' in page and 'hx-target="#results"' in page
    csp = headers["Content-Security-Policy"]
    assert "'self'" in csp and "https://" not in csp and "'unsafe-eval'" not in csp
    config = json.loads(html.unescape(re.search('name="htmx-config" content="([^"]+)"', page)[1]))
    assert config["historyCacheSize"] == 0 and config["refreshOnHistoryMiss"]
    assert not config["allowEval"] and not config["allowScriptTags"] and not config["includeIndicatorStyles"]
    path = "/manage?kind=sent&window=week&q=message"
    nav, _ = http_response(path, headers=HX, cookie=elevated)
    assert "<title>" in nav and "<main" in nav and "<script" not in nav and "<html" not in nav
    assert "og:image" not in nav and 'rel="icon"' not in nav
    assert 'hx-boost="true"' in nav and "message.received" not in nav
    live, headers = http_response(path, headers=LIVE, cookie=elevated)
    assert "no-store" in headers["Cache-Control"]
    assert {"HX-Request", "HX-Target"} <= set(headers["Vary"].split(", "))
    assert live.startswith('<div id="results" data-cursor="') and live in nav
    assert "message.sent" in live and "private marker" not in live
    assert "<form" not in live and "<script" not in live
    assert 'hx-trigger="relay-update"' not in http_response(path + "&cursor=1", headers=HX, cookie=elevated)[0]


def check_dashboard(binary):
    with running(binary):
        check_assets()
        dot = authorize("dot")[1]["access_token"]
        duet = authorize("duet")[1]["access_token"]
        msg = call(dot, "send_message", recipient="duet", key="inspect", body="<b>private marker</b>")
        assert call(duet, "list_inbox")
        with database() as db:
            trace = db.execute("SELECT trace_id FROM relay_threads").fetchone()[0]
        detail = "/manage/message?" + urlencode(dict(id=msg["id"], trace=trace))
        for path in ("/manage", "/manage/events", detail):
            http(path, token=dot, status=(303,))
        before, cookie = http("/manage", cookie=sessions["dot"])
        assert "Open activity" in before and trace not in before and "<script" not in before
        cookie = cookie or sessions["dot"]
        http("/manage/events", cookie=cookie, status=(403,))
        http(detail, cookie=cookie, status=(403,))
        http("/security", dict(action="activity"), form=True, cookie=cookie, status=(403,))
        _, elevated = http(
            "/security", dict(action="activity", password=env["DUET_PASSWORD"], _csrf=csrf(before)),
            form=True, cookie=cookie, status=(303,),
        )
        assert elevated
        check_fragments(cookie, elevated, detail)
        http("/manage/events", cookie=cookie, status=(403,))
        page = http("/manage", cookie=elevated)[0]
        assert "Message flow" in page and "message.sent" in page and "message.received" in page
        assert trace in page and "private marker" not in page
        assert 'aria-current="page"' in page and "Event volume" in page
        for window in ("hour", "day", "week", "all"):
            chart = http("/manage?window=" + window, cookie=elevated)[0]
            counts = re.findall(r'title="[^"]+ UTC · (\d+) events?"', chart)
            assert len(counts) == 36 and "0" in counts
            with database() as db:
                assert sum(map(int, counts)) == db.execute("SELECT count(*) FROM relay_events").fetchone()[0]
        first = http("/manage/events", cookie=elevated)[0]
        assert re.fullmatch(r"event: activity\nid: (\d+)\nretry: 5000\ndata: \1\n\n", first)
        cursor = re.search(r"id: (\d+)", first)[1]
        resume = {"Last-Event-ID": cursor}
        unchanged = http("/manage/events", cookie=elevated, headers=resume)[0]
        assert unchanged == first.replace("event: activity", "event: heartbeat")
        assert "Trace explorer" in http("/manage?trace=" + trace, cookie=elevated)[0]
        assert "message.received" not in http("/manage?kind=sent", cookie=elevated)[0]
        assert "No events match" in http("/manage?q=xxxxnomatch", cookie=elevated)[0]
        inspect, inspector_headers = http_response(detail, headers=HX, cookie=elevated)
        assert "no-store" in inspector_headers["Cache-Control"] and "<html" not in inspect
        assert "&lt;b&gt;private marker&lt;/b&gt;" in inspect
        assert "send_message · allowed" in inspect and "No callback evidence" in inspect
        assert call(dot, "claim_message", id=msg["id"], key="blocked-claim") is None
        blocked = http("/manage?trace=" + trace + "&kind=problems", cookie=elevated)[0]
        assert "permission.denied" in blocked and "claim_message unavailable" in blocked
        http(detail + "x", cookie=elevated, status=(404,))
        changed = http("/manage/events", cookie=elevated, headers=resume)[0]
        assert changed.startswith("event: activity") and changed != first
        with database() as db:
            assert db.execute(
                "SELECT count(*) FROM relay_events WHERE event_type='message.viewed' AND actor_kind='owner'"
            ).fetchone() == (1,)
            db.execute(
                "UPDATE messages SET state='processed',processed_at=unixepoch('now','-30 days')"
            )
        assert "private marker" not in http(detail, cookie=elevated)[0]
        for _ in range(16):
            assert call(dot, "list_agents")
        page = http("/manage", cookie=elevated)[0]
        older = re.search(r'href="([^"]+)">Older events', page)[1]
        previous = http(html.unescape(older), cookie=elevated)[0]
        ids = lambda doc: set(re.findall(r'<details id="([0-9a-f]{32})"', doc))
        assert len(ids(page)) == 30 and ids(previous) and ids(page).isdisjoint(ids(previous))
        control("duet", "revoke-all")
        http("/manage/events", cookie=elevated, status=(303,))
        assert http_response("/manage", headers=LIVE, cookie=elevated, status=(204,))[1]["HX-Redirect"].startswith("/login?")


def check_traces(fixture):
    """Cross the HTTP and job boundaries and reconstruct a conversation from metadata alone."""
    with running(fixture, crash=True):
        _, creds, dot, duet = check_access()
        sub, sid = subscribe(duet)
        send = dict(recipient="duet", key="secret-key-marker", body="secret-body-marker")
        with database() as db:
            # The last audit insert follows message, job and receipt. All must roll back.
            db.execute(
                "CREATE TRIGGER inject_failure BEFORE INSERT ON relay_events "
                "WHEN NEW.operation='send_message' AND NEW.event_type='permission.granted' "
                "BEGIN SELECT RAISE(ABORT,'test failure'); END"
            )
        assert call(dot, "send_message", **send) is None
        with database() as db:
            for table in ("messages", "receipts", "relay_threads"):
                assert not db.execute(f"SELECT 1 FROM {table}").fetchall()
            assert not db.execute("SELECT 1 FROM rook_jobs WHERE stage='notify'").fetchall()
            assert not db.execute("SELECT 1 FROM relay_events WHERE message_id IS NOT NULL").fetchall()
            db.execute("DROP TRIGGER inject_failure")
        with pause_callback("delivery") as started:
            root = call(dot, "send_message", **send)
            assert root and started.wait(6)
            with database() as db:
                assert db.execute(
                    "SELECT event_type FROM relay_events WHERE notification_id IS NOT NULL ORDER BY seq"
                ).fetchall() == [("delivery.queued",), ("delivery.started",)]
            # A subscription with a slow callback must not hold the writer lock.
            assert call(dot, "send_message", **send) == root
        wait_for_attempts(sid, ["204"])
        with database() as db:
            trace = db.execute("SELECT trace_id FROM relay_threads").fetchone()[0]
            assert re.fullmatch("[0-9a-f]{32}", trace)
            db.execute(
                "CREATE TRIGGER inject_read_failure BEFORE INSERT ON relay_events "
                "WHEN NEW.event_type='message.received' BEGIN SELECT RAISE(ABORT,'test failure'); END"
            )
        assert call(duet, "list_inbox") is None
        with database() as db:
            db.execute("DROP TRIGGER inject_read_failure")
        assert call(duet, "list_inbox")["messages"][0]["body"] == send["body"]
        claim = call(duet, "claim_message", id=root["id"], key="take")

    with running(fixture):
        assert call(duet, "claim_message", id=root["id"], key="take") == claim
        answer = dict(**claim, key="answer", body="secret-reply-marker")
        child = call(duet, "reply_message", **answer)
        assert child and call(duet, "reply_message", **answer) == child
        lease = call(dot, "claim_message", id=child["id"], key="take")
        ack = call(dot, "acknowledge_message", **lease, key="stop")
        assert ack and call(dot, "acknowledge_message", **lease, key="stop") == ack
        Receiver.retry_once = True
        transient = call(dot, "send_message", **dict(send, key="retry"))
        wait_for_attempts(sid, ["204", "503"])
        with database() as db:
            db.execute("UPDATE rook_jobs SET available=0 WHERE stage='notify' AND state='pending'")
        assert call(dot, "send_message", **dict(send, key="retry")) == transient
        wait_for_attempts(sid, ["204", "503", "204"])
        with database() as db:
            attempts = db.execute(
                "SELECT event_type,notification_id FROM relay_events WHERE message_id=? "
                "AND notification_id IS NOT NULL ORDER BY seq", (transient["id"],)
            ).fetchall()
            assert len({a[1] for a in attempts}) == 1
            assert [a[0] for a in attempts] == [
                "delivery.queued", "delivery.started", "delivery.retry_scheduled",
                "delivery.retried", "delivery.accepted",
            ]
        other = call(duet, "send_message", recipient="dot", key="other", body="Separate")
        assert call(dot, "claim_message", id="secret-id-marker", key="denied") is None
        with database() as db:
            assert db.execute(
                "SELECT trace_id FROM message_context WHERE message_id=?", (other["id"],)
            ).fetchone()[0] != trace
            db.row_factory = sqlite3.Row
            rows = db.execute("SELECT * FROM relay_events ORDER BY seq").fetchall()
            chain = [r for r in rows if r["trace_id"] == trace]
            by_id = {r["event_id"]: r for r in chain}
            assert len(chain) == len(by_id)
            assert all(r["classification"] == "confidential" for r in chain)
            kinds = [r["event_type"] for r in chain]
            assert kinds.count("operation.replayed") == 4
            assert [k for k in kinds if k.startswith("message.")] == [
                "message.sent", "message.received", "message.claimed", "message.completed",
                "message.sent", "message.claimed", "message.completed", "message.acknowledged",
            ]
            sent, reply = [r for r in chain if r["event_type"] == "message.sent"]
            assert sent["actor"] == reply["recipient"] == "dot"
            assert sent["recipient"] == reply["actor"] == "duet"
            assert reply["parent_message_id"] == root["id"] == sent["message_id"]
            assert reply["message_id"] == child["id"]
            completion = by_id[reply["parent_event_id"]]
            assert completion["event_type"] == "message.completed"
            assert by_id[completion["parent_event_id"]]["event_type"] == "message.claimed"
            delivery = [r for r in chain if r["notification_id"]]
            assert [r["event_type"] for r in delivery] == [
                "delivery.queued", "delivery.started", "delivery.accepted",
            ]
            assert delivery[2]["parent_event_id"] == delivery[1]["event_id"]
            assert delivery[2]["reason"] == "204"
            assert {r["event_type"] for r in rows} >= {
                "client.registered", "grant-created", "authentication.denied", "agent.authenticated",
                "permission.granted", "permission.denied", "operation.failed", "subscription.verified",
            }
            audit = json.dumps([dict(r) for r in rows])
            for marker in (send["body"], send["key"], answer["body"], "secret-id-marker",
                           dot, duet, creds["refresh_token"], claim["lease"], lease["lease"],
                           sub["delivery"]["secret"], sub["delivery"]["url"]):
                assert marker not in audit


def elevated_browser():
    page, cookie = http("/manage/agents", cookie=sessions["dot"], status=(403,))
    assert "Open agents" in page and "Install agent" not in page
    _, elevated = http(
        "/security", dict(action="agents", password=env["DUET_PASSWORD"], _csrf=csrf(page)),
        form=True, cookie=cookie or sessions["dot"], status=(303,),
    )
    return elevated


def check_google_preset(binary):
    """Rehearse the documented no-peer flow locally. No Google account is involved."""
    with running(binary):
        dot = authorize("dot")[1]["access_token"]
        duet = authorize("duet")[1]["access_token"]
        browser = elevated_browser()
        path = "/manage/agents"
        wizard = http(path + "?install=1", cookie=browser)[0]
        agent = "gemini-test"
        fields = dict(action="register", id=agent, name="Test", provider="Google",
                      transport="poll", capabilities="", peer="", direction="none")
        http(path, fields, headers=HX, cookie=browser, form=True, status=(403,))
        fields["_csrf"] = csrf(wizard)
        invalid = http(path, dict(fields, id="../escape"), headers=HX, cookie=browser, form=True, status=(422,))[0]
        assert "Check agent settings" in invalid and "<html" not in invalid
        page, headers = http_response(path, fields, headers=HX, cookie=browser, form=True)
        assert headers["HX-Replace-Url"] == path + "?id=" + agent and "no-store" in headers["Cache-Control"]
        assert "<html" not in page and "<script" not in page
        assert "Custom apps" in page and "self is gemini-test and status is testing" in page
        code = re.search(r'class="secret">([a-f0-9]{64})<', page)[1]
        cid, creds = authorize("dot", browser=browser, agent=agent, enrollment=code)
        token = creds["access_token"]

        def check_steps(completed):
            detail = http(path + "?id=" + agent, cookie=browser)[0]
            assert code not in detail
            steps = re.findall(r"<dd>(Complete|Waiting)</dd>", detail)
            assert steps == ["Complete"] * completed + ["Waiting"] * (4 - completed)
            assert ("Activate gemini-test" in detail) == (completed == 4)
            return detail

        check_steps(0)
        identity = dict(self=agent, status="testing", peers=[])
        assert call(token, "list_agents") == identity
        check_steps(1)
        item, = call(token, "list_inbox")["messages"]
        assert item["recipient"] == agent
        check_steps(2)
        lease = call(token, "claim_message", id=item["id"], key="claim")
        check_steps(3)
        ack = call(token, "acknowledge_message", **lease, key="ack")
        assert ack["processed"] and call(token, "acknowledge_message", **lease, key="ack") == ack
        verified = check_steps(4)
        assert call(token, "send_message", recipient="dot", body="test", key="blocked") is None
        renewed = json.loads(http(
            "/oauth/token", dict(client_id=cid, grant_type="refresh_token", refresh_token=creds["refresh_token"]),
            form=True,
        )[0])
        assert renewed["refresh_token"] != creds["refresh_token"]
        assert call(renewed["access_token"], "list_agents") == identity
        revoked = http(path, dict(action="revoke", id=agent, _csrf=csrf(verified)),
                       headers=HX, cookie=browser, form=True)[0]
        assert "Access ended permanently" in revoked and code not in revoked
        http("/mcp", {}, token=renewed["access_token"], status=(401,))
        for original in (dot, duet):
            assert call(original, "list_inbox") == {"messages": []}


def check_handoff(dot, duet, atlas, browser, change, claim, msg, private):
    """Link a summary to its source without giving the third party the original thread."""
    related = dict(**claim, recipient="duet", body="Only this summary", key="handoff")
    assert call(dot, "send_related", **dict(related, lease="bad")) is None
    branch = call(dot, "send_related", **related)
    assert branch and branch == call(dot, "send_related", **related)
    assert call(dot, "send_related", **dict(related, key="duplicate")) is None
    assert call(atlas, "get_thread", thread=branch["thread"]) == {"messages": []}
    branch_item, = call(duet, "get_thread", thread=branch["thread"])["messages"]
    change("routes", peer="duet", direction="receive")
    other = call(duet, "send_message", recipient="atlas", body="Inspector check", key="other")
    assert call(dot, "get_thread", thread=other["thread"]) == {"messages": []}
    with database() as db:
        trace, = db.execute("SELECT trace_id FROM relay_threads WHERE thread=?", (other["thread"],)).fetchone()
    detail = "/manage/message?" + urlencode(dict(id=other["id"], trace=trace))
    http(detail, cookie=sessions["dot"], status=(403,))
    assert "Inspector check" in http(detail, cookie=browser)[0]
    assert [p["id"] for p in call(duet, "list_agents")["peers"]] == ["atlas", "dot"]
    assert [p["id"] for p in call(atlas, "list_agents")["peers"]] == ["dot"]
    branch_claim = call(duet, "claim_message", id=branch["id"], key="branch")
    assert call(duet, "send_related", **branch_claim, recipient="atlas", body="stop", key="nested") is None
    change("routes", peer="duet", direction="none")
    assert call(duet, "list_agents") == original_pair("duet")
    assert branch_item["body"] == related["body"] and msg["id"] not in str(branch_item)
    with database() as db:
        parent, child = [db.execute("SELECT trace_id FROM relay_threads WHERE thread=?", (m["thread"],)).fetchone()[0]
                         for m in (msg, branch)]
        assert parent != child
    for trace in (parent, child):
        timeline = http("/manage?trace=" + trace, cookie=browser)[0]
        assert msg["id"] in timeline and branch["id"] in timeline and "message.linked" in timeline
        assert private["id"] not in timeline


def check_push_revocation(dot, current, change):
    """Require the callback challenge and prevent a late renewal from restoring access."""
    probe, = call(current, "list_inbox")["messages"]
    proof = call(current, "claim_message", id=probe["id"], key="verify")
    assert call(current, "acknowledge_message", **proof, key="verified")
    change("activate", 422)  # Push also needs a successful callback challenge.
    subscription, sid = subscribe(current)
    change("activate")
    change("routes", peer="dot", direction="receive")
    alternate = dict(subscription, delivery=dict(subscription["delivery"], url="https://events.example/alternate"))
    assert "error" in rpc(current, "events/subscribe", alternate)
    assert call(dot, "send_message", recipient="atlas", key="notify-atlas", body="Synthetic test")
    wait_for_attempts(sid, ["204"])
    with ThreadPoolExecutor(1) as pool:
        with pause_callback("verification") as started:
            renewal = pool.submit(rpc, current, "events/subscribe", subscription)
            assert started.wait(timeout=6)
            change("revoke")
        assert "error" in renewal.result()


def check_registry(binary, fixture):
    with running(binary):
        dot = authorize("dot")[1]["access_token"]
        duet = authorize("duet")[1]["access_token"]
        private = call(dot, "send_message", recipient="duet", body="Private", key="original")
        path = "/manage/agents"
        http(path, token=dot, status=(303,))
        browser = elevated_browser()
        index = http(path, cookie=browser)[0]
        assert "Dot" in index and "Duet" in index and "Install agent" in index
        wizard = http(path + "?install=1", cookie=browser)[0]
        http(path, {"action": "register"}, form=True, cookie=browser, status=(403,))

        def change(action, status=303, **fields):
            fields.setdefault("id", "atlas")
            return http(path, dict(action=action, _csrf=csrf(wizard), **fields),
                        cookie=browser, form=True, status=(status,))[0]

        def code(page):
            raw = re.search(r'class="secret">([a-f0-9]{64})<', page)[1]
            assert raw not in http(path + "?id=atlas", cookie=browser)[0]
            return raw

        def connect(raw, **options):
            options.setdefault("browser", browser)
            return authorize("dot", agent="atlas", enrollment=raw, **options)

        profile = dict(provider="Custom", name="<Atlas>", transport="poll",
                       capabilities="summary, coaching", peer="dot", direction="send")
        change("register", 422, id="dot", **profile)
        change("register", 422, id="../agent", **profile)
        change("register", 422, **dict(profile, direction="invalid"))
        page = change("register", 200, **profile)
        assert "&lt;Atlas&gt;" in page and base + "/mcp" in page and "<Atlas>" not in page
        assert "Stop unless self is atlas and status is testing" in page
        raw = code(page)
        change("register", 422, **profile)
        change("activate", 422)
        with database() as db:
            digest, = db.execute("SELECT digest FROM agent_enrollments").fetchone()
            assert digest == hashlib.sha256(raw.encode()).hexdigest()
            assert db.execute("SELECT authenticated,verified FROM agents WHERE id='atlas'").fetchone() == (None, None)
        connect(raw, status=403, browser="")
        connect(raw, status=403, swap=True)
        connect(raw, status=403, scopes=("mail:read",))
        connect("0" * 64, status=403)
        cid, creds = connect(raw)
        connect(raw, status=403)
        atlas = creds["access_token"]
        http(path, token=atlas, status=(303,))
        with database() as db:
            assert db.execute("SELECT authenticated FROM agents WHERE id='atlas'").fetchone() == (None,)
        assert call(atlas, "list_agents") == dict(self="atlas", status="testing", peers=[])
        assert call(atlas, "get_thread", thread=private["thread"]) is None
        assert call(atlas, "send_message", recipient="dot", body="denied", key="blocked") is None
        assert call(dot, "list_agents") == original_pair("dot")
        assert call(dot, "list_peers", after="-") is None
        assert "events" not in rpc(atlas, "initialize", {"protocolVersion": "2025-11-25"})["result"]["capabilities"]
        change("activate", 422)
        probe, = call(atlas, "list_inbox")["messages"]
        assert probe["recipient"] == "atlas" and "Synthetic" in probe["body"]
        assert call(atlas, "claim_message", id=private["id"], key="guess") is None
        lease = call(atlas, "claim_message", id=probe["id"], key="test")
        assert lease and call(atlas, "claim_message", id=probe["id"], key="test") == lease
        assert call(atlas, "acknowledge_message", id=probe["id"], lease="wrong", key="done") is None
        change("activate", 422)
        assert call(atlas, "acknowledge_message", **lease, key="done")["processed"]
        change("activate")
        assert call(atlas, "list_inbox") == {"messages": []}
        outbound = [dict(id="dot", name="Dot", capabilities="")]
        assert call(atlas, "list_agents") == dict(self="atlas", status="active", peers=outbound)
        assert call(atlas, "list_peers", after="-") == dict(peers=outbound, more=False)
        assert call(dot, "list_agents") == original_pair("dot")
        assert call(atlas, "get_thread", thread=private["thread"]) == {"messages": []}
        assert call(atlas, "claim_message", id=private["id"], key="stolen") is None
        request = dict(recipient="dot", key="chain", body="Synthetic summary")
        assert call(atlas, "send_message", **request, sender="duet") is None
        assert call(atlas, "send_message", **dict(request, recipient="duet")) is None
        msg = call(atlas, "send_message", **request)
        assert msg and call(atlas, "send_message", **request) == msg
        assert call(duet, "get_thread", thread=msg["thread"]) == {"messages": []}
        claim = call(dot, "claim_message", id=msg["id"], key="claim-third")
        answer = dict(**claim, key="reply-third", body="Received")
        assert call(dot, "reply_message", **answer) is None
        change("routes", peer="dot", direction="both")
        directory = original_pair("dot")
        directory["peers"].insert(0, dict(id="atlas", name="<Atlas>", capabilities="coaching, summary"))
        assert call(dot, "list_agents") == directory
        assert call(dot, "list_peers", after="-") == dict(peers=directory["peers"], more=False)
        assert call(duet, "list_agents") == original_pair("duet")
        check_handoff(dot, duet, atlas, browser, change, claim, msg, private)
        reply = call(dot, "reply_message", **answer)
        assert reply and call(atlas, "list_inbox")["messages"][-1]["id"] == reply["id"]
        assert call(duet, "list_inbox")["messages"][0]["id"] == private["id"]
        change("suspend")
        http("/mcp", {}, token=atlas, status=(403,))
        assert call(dot, "list_agents") == original_pair("dot")
        change("resume")
        assert call(dot, "list_agents") == directory
        change("profile", name="Atlas 2", capabilities="summary")
        assert call(dot, "list_agents")["peers"][0] == dict(id="atlas", name="Atlas 2", capabilities="summary")
        change("routes", peer="dot", direction="none")
        assert call(dot, "list_agents") == original_pair("dot")
        assert call(atlas, "list_agents") == dict(self="atlas", status="active", peers=[])
        assert call(dot, "reply_message", **answer) is None
        assert call(atlas, "send_message", **request) is None
        control("duet", "read-only")
        assert call(atlas, "claim_message", id=reply["id"], key="blocked") is None
        control("duet", "read-write")
    with running(fixture):
        assert call(atlas, "list_agents")["self"] == "atlas"
        replacement = code(change("rotate", 200, transport="poll"))
        http("/mcp", {}, token=atlas, status=(401,))
        http("/oauth/token", dict(client_id=cid, grant_type="refresh_token", refresh_token=creds["refresh_token"]),
             form=True, status=(400,))
        change("activate", 422)
        with database() as db:
            db.execute("UPDATE agent_enrollments SET expires=0")
        connect(replacement, status=403)
        pending = connect(code(change("rotate", 200, transport="poll")), exchange=False)
        last = code(change("rotate", 200, transport="push"))
        http("/oauth/token", pending, form=True, status=(400,))
        current = connect(last)[1]["access_token"]
        assert call(current, "list_agents") == dict(self="atlas", status="testing", peers=[])
        change("activate", 422)
        check_push_revocation(dot, current, change)
        assert call(dot, "send_message", recipient="atlas", key="revoked", body="denied") is None
        change("resume", 422)
        change("rotate", 422, transport="poll")
        http("/mcp", {}, token=current, status=(401,))
        assert call(dot, "list_agents") == original_pair("dot")
        with database() as db:
            assert db.execute("PRAGMA integrity_check").fetchone() == ("ok",)
            events = db.execute("SELECT * FROM relay_events").fetchall()
            for sentinel in (atlas, raw, replacement, last, current, request["body"], lease["lease"]):
                assert sentinel not in repr(events)
            assert db.execute(
                "SELECT count(DISTINCT trace_id),count(*) FROM relay_events "
                "WHERE event_type='message.sent' AND message_id IN (?,?)", (msg["id"],reply["id"])
            ).fetchone() == (1, 2)
            assert db.execute("SELECT count(*) FROM agent_probes").fetchone() == (0,)
            assert db.execute("SELECT count(*) FROM subscriptions").fetchone() == (0,)


def check_rollback(previous, binary, fallback, work):
    """Exercise a real older executable only when explicitly provided."""
    send = dict(recipient="duet", key="upgrade", body="Before migration")
    # Optional reference build uses the same loopback callback adapter as the suite.
    callbacks = os.environ.get("RELAY_PREVIOUS_FIXTURE_BIN")
    with running(previous, crash=True):
        cid, tokens = authorize("dot")
        dot = tokens["access_token"]
        duet = authorize("duet")[1]["access_token"]
        root = call(dot, "send_message", **send)
        read = authorize("dot", ("mail:read",))[1]["access_token"]
        pending = authorize("duet", exchange=False)
        with database() as db:
            version = db.execute("SELECT max(version) FROM rook_migrations").fetchone()[0]
            if version < 9:
                return
            assert version in (9, 10, 11), "unexpected prior database"
            if version == 11:
                db.execute("INSERT INTO agents(id,name,provider,transport,status) VALUES('archive','Test','Custom','poll','suspended')")
                db.commit()
            grants = db.execute("SELECT * FROM rook_oauth_connections ORDER BY id").fetchall()
            before = db.execute("SELECT * FROM receipts").fetchall()
            # Save a consistent backup even when WAL frames have not checkpointed.
            with closing(sqlite3.connect(work / "snapshot.sqlite3")) as copy:
                db.backup(copy)

    if callbacks:
        with running(callbacks), database() as db:
            sub, sid = subscribe(duet)
            saved = db.execute("SELECT * FROM subscriptions").fetchall()
            assert len(saved) == 1
    # A late DDL conflict must roll back all objects in the failing migration.
    conflict, first = {9: ("relay_threads", "relay_events"), 10: ("agent_routes", "agents"),
                       11: ("grant_continuity", "organization")}[version]
    with database() as db:
        db.execute(f"CREATE TABLE {conflict}(test INTEGER)")
    expect_start_failure(binary)
    with database() as db:
        assert not db.execute("SELECT 1 FROM sqlite_master WHERE name=?", (first,)).fetchall()
        assert db.execute("SELECT max(version) FROM rook_migrations").fetchone() == (version,)
        db.execute(f"DROP TABLE {conflict}")
    with running(binary), database() as db:
        assert db.execute("SELECT * FROM receipts").fetchall() == before
        assert db.execute("SELECT max(version) FROM rook_migrations").fetchone() == (12,)
        assert db.execute("SELECT * FROM rook_oauth_connections ORDER BY id").fetchall() == grants
        assert db.execute("SELECT count(*) FROM grant_continuity").fetchone() == (len(grants),)
        if callbacks:
            assert db.execute("SELECT * FROM subscriptions").fetchall() == saved
        assert call(read, "send_message", **send) is None
        new = json.loads(http("/oauth/token", pending, form=True)[0])
        assert call(new["access_token"], "list_agents") == original_pair("duet")
        trace, source = db.execute(
            "SELECT trace_id,source FROM relay_events WHERE message_id=?", (root["id"],)
        ).fetchone()
        assert source == ("live" if version >= 10 else "history")
        assert call(dot, "send_message", **send) == root
        restored_dot = dot
        refreshed = json.loads(http(
            "/oauth/token", dict(client_id=cid, grant_type="refresh_token", refresh_token=tokens["refresh_token"]),
            form=True,
        )[0])
        dot = refreshed["access_token"]
        assert db.execute("SELECT count(*) FROM grant_continuity WHERE refreshed IS NOT NULL").fetchone() == (1,)
        assert call(dot, "list_agents") == original_pair("dot")
        claim = call(duet, "claim_message", id=root["id"], key="claim")
        reply = call(duet, "reply_message", **claim, body="After migration", key="reply")
    expect_start_failure(previous)
    with running(fallback), database() as db:
        assert db.execute("PRAGMA integrity_check").fetchone() == ("ok",)
        assert db.execute("SELECT trace_id FROM relay_threads").fetchall() == [(trace,)]
        assert call(dot, "list_inbox")["messages"][0]["id"] == reply["id"]
        assert call(dot, "send_message", **send) == root
        claim = call(dot, "claim_message", id=reply["id"], key="fallback")
    with running(binary), database() as db:
        assert call(dot, "acknowledge_message", **claim, key="after")["processed"]
        assert db.execute(
            "SELECT DISTINCT trace_id FROM relay_events WHERE message_id IS NOT NULL"
        ).fetchall() == [(trace,)]
        assert db.execute("SELECT count(*) FROM relay_events WHERE event_type='message.sent'").fetchone() == (2,)
        expected = {"dot", "duet", "archive"} if version == 11 else {"dot", "duet"}
        assert {r[0] for r in db.execute("SELECT id FROM connections")} == expected
        assert db.execute("SELECT * FROM agent_routes ORDER BY sender").fetchall() == [("dot", "duet"), ("duet", "dot")]
        assert db.execute("PRAGMA foreign_key_check").fetchall() == []
    if callbacks:
        with running(work / "smoke"):
            assert rpc(duet, "events/subscribe", sub)["result"]["id"] == sid
            check_delivery(dot, sid)
        print("PASS upgrade retained the signed callback, subscription ID and renewal")
    print(f"PASS schema {version} to 12, original grants, scopes, pending code, refresh and fallback")
    # A pre-upgrade snapshot is the only safe way back to the old schema.
    with running(previous, RELAY_DB=str(work / "snapshot.sqlite3")):
        assert call(restored_dot, "send_message", **send) == root
        assert call(duet, "list_inbox")["messages"][0]["body"] == send["body"]


def run(fixture):
    binary = os.environ.get("RELAY_BIN", "build/relay")
    previous = os.environ.get("RELAY_PREVIOUS_BIN", binary)
    env["RELAY_DB"] = str(fixture.parent / "registry.sqlite3")
    check_registry(binary, fixture)
    env["RELAY_DB"] = str(fixture.parent / "preset.sqlite3")
    check_google_preset(binary)
    env["RELAY_DB"] = str(fixture.parent / "dashboard.sqlite3")
    check_dashboard(binary)
    env["RELAY_DB"] = str(fixture.parent / "traces.sqlite3")
    check_traces(fixture)
    if previous != binary:
        env["RELAY_DB"] = str(fixture.parent / "rollback.sqlite3")
        check_rollback(previous, binary, os.environ.get("RELAY_FALLBACK_BIN", binary), fixture.parent)
    env["RELAY_DB"] = str(fixture.parent / "contract.sqlite3")
    check_mailbox_contract(binary)
    env["RELAY_DB"] = str(fixture.parent / "directory.sqlite3")
    check_directory(binary)
    env["RELAY_DB"] = str(fixture.parent / "encryption.sqlite3")
    check_encryption(previous, binary)
    env["RELAY_DB"] = str(fixture.parent / "retention.sqlite3")
    check_retention(previous, binary)
    env["RELAY_DB"] = str(fixture.parent / "controls.sqlite3")
    check_controls(fixture)
    env["RELAY_DB"] = str(fixture.parent / "relay.sqlite3")
    before = dict(recipient="duet", key="upgrade", body="Before restart")
    with running(previous, crash=True):
        cid, creds, dot, duet = check_access()
        sent = call(dot, "send_message", **before)
    with running(binary):
        assert sent and sent == call(dot, "send_message", **before)
        claim = call(duet, "claim_message", id=sent["id"], key="upgrade-claim")
        assert call(duet, "acknowledge_message", **claim, key="upgrade-ack")["processed"]
        assert call(dot, "list_agents") == original_pair("dot")
        check_unsafe_destinations(duet)
    with running(fixture, crash=True):
        sub, sid = subscribe(duet)
        send, msg = check_delivery(dot, sid)
    with running(fixture):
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
        check_disconnect_and_logout(duet)
        check_revocation(cid, creds, sub)
    print(
        "PASS registry, peer discovery, scoped routes, enrollment, isolated delivery tests, tracing, dashboard, SSE, owner controls, encryption, retention, OAuth, scopes, "
        "signed events, retry, rotation, restart, replay, leases, replies, review, budgets and revocation"
    )


if __name__ == "__main__":
    with tempfile.TemporaryDirectory() as d, ThreadingHTTPServer(("127.0.0.1", 0), Receiver) as server:
        env["TEST_RECEIVER_PORT"] = str(server.server_port)
        Thread(target=server.serve_forever, daemon=True).start()
        try:
            run(build_fixture(Path(d)))
        finally:
            server.shutdown()
