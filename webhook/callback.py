"""One bounded HTTPS request. Called directly by the Roc host, never a server."""

import base64
import hashlib
import hmac
import http.client
import ipaddress
import json
import os
import secrets
import socket
import ssl
import time
from urllib.parse import urlsplit

from cryptography.hazmat.primitives.ciphers.aead import AESGCM


def public_address(address):
    ip = ipaddress.ip_address(address)
    if ip.version == 6 and (
        ip.ipv4_mapped or ip.teredo or ip.sixtofour or ip in ipaddress.ip_network("64:ff9b::/96")
    ):
        return False
    return ip.is_global and not (
        ip.is_multicast
        or ip.is_reserved
        or ip.is_loopback
        or ip.is_link_local
        or ip.is_unspecified
        or ip.is_private
    )


def endpoint(url):
    if (
        not url.isascii()
        or any(ord(c) <= 32 or ord(c) == 127 for c in url)
        or "#" in url
        or "\\" in url
    ):
        raise ValueError("URL")
    dest = urlsplit(url)
    if (
        dest.scheme != "https"
        or not dest.hostname
        or dest.username is not None
        or dest.port not in (443, None)
        or "%" in dest.netloc
        or len(url) > 4096
    ):
        raise ValueError("HTTPS callback required")
    return dest


def post(url, data, headers):
    dest = endpoint(url)
    # Resolve once, vet all answers, connect the socket directly, preserve TLS SNI.
    addresses = socket.getaddrinfo(dest.hostname, 443, type=socket.SOCK_STREAM)
    if not addresses or not all(public_address(a[4][0]) for a in addresses):
        raise ValueError("non-public destination")
    ctx = ssl.create_default_context()
    conn = http.client.HTTPSConnection(dest.hostname, timeout=4, context=ctx)
    family, kind, proto, _, address = addresses[0]
    with socket.socket(family, kind, proto) as raw:
        raw.settimeout(4)
        raw.connect(address)
        conn.sock = ctx.wrap_socket(raw, server_hostname=dest.hostname)
        try:
            path = (dest.path or "/") + ("?" + dest.query if dest.query else "")
            conn.request("POST", path, data, headers)
            response = conn.getresponse()
            return response.status, response.read(4097)
        finally:
            conn.close()


def signing_key(secret):
    if not secret.startswith("whsec_"):
        raise ValueError("secret")
    key = base64.b64decode(secret[6:], validate=True)
    if not 24 <= len(key) <= 64:
        raise ValueError("length")
    return key


def signed(url, sid, keys, event, body):
    data = json.dumps(body, separators=(",", ":")).encode()
    stamp = str(int(time.time()))
    content = f"{event}.{stamp}.".encode() + data
    signatures = [
        "v1," + base64.b64encode(hmac.digest(key, content, hashlib.sha256)).decode() for key in keys
    ]
    return post(
        url,
        data,
        {
            "Content-Type": "application/json",
            "webhook-id": event,
            "webhook-timestamp": stamp,
            "webhook-signature": " ".join(signatures),
            "X-MCP-Subscription-Id": sid,
        },
    )


def execute(request, key):
    cipher = AESGCM(key)
    sid = request["sid"]
    aad = sid.encode()

    def unpack(value):
        packed = base64.b64decode(value, validate=True)
        return json.loads(cipher.decrypt(packed[:12], packed[12:], aad))

    if "verify" in request:
        delivery = request["verify"]
        url = delivery["url"]
        secret = signing_key(delivery["secret"])
        challenge = secrets.token_urlsafe(32)
        status, data = signed(
            url,
            sid,
            [secret],
            "verify_" + secrets.token_hex(16),
            {"type": "verification", "challenge": challenge},
        )
        if not (
            200 <= status < 300
            and len(data) <= 4096
            and hmac.compare_digest(json.loads(data)["challenge"], challenge)
        ):
            raise ValueError("challenge")
        value = dict(url=url, secret=delivery["secret"])
        if request.get("previous"):
            old = unpack(request["previous"])
            if old["secret"] != value["secret"]:
                value.update(previous=old["secret"], until=int(time.time()) + 300)
            elif old.get("until", 0) > time.time():
                value.update(previous=old["previous"], until=old["until"])
        nonce = secrets.token_bytes(12)
        return base64.b64encode(
            nonce + cipher.encrypt(nonce, json.dumps(value).encode(), aad)
        ).decode()

    target = unpack(request["sealed"])
    keys = [signing_key(target["secret"])]
    if target.get("until", 0) > time.time():
        keys.append(signing_key(target["previous"]))
    event = request["event"]
    status, _ = signed(
        target["url"],
        sid,
        keys,
        event,
        {
            "name": "inbox.message_created",
            "timestamp": request["stamp"],
            "eventId": event,
            "data": {"message_id": request["message"]},
        },
    )
    return str(status)


def main():
    try:
        print(
            execute(
                json.loads(os.environ["CALLBACK_INPUT"]),
                bytes.fromhex(os.environ["WEBHOOK_ENCRYPTION_KEY"]),
            ),
            end="",
        )
    except Exception:
        # Do not echo callback credentials, URLs or exceptions to the host log.
        raise SystemExit(1) from None


if __name__ == "__main__":
    main()
