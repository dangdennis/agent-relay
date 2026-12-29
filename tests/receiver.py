#!/usr/bin/python3 -I
"""Offline double for the Rook worker. No network traffic or real credentials."""

import base64
import json
import os
import secrets
import time
from pathlib import Path


def respond(req):
    assert len(bytes.fromhex(os.environ["WEBHOOK_ENCRYPTION_KEY"])) == 32
    assert len(req["sid"]) == 64
    if "verify" in req:
        target = req["verify"]
        assert target["secret"].startswith("whsec_")
        paths = {"https://events.example/test": "204", "https://events.example/gone": "410"}
        status = paths[target["url"]]
        if req.get("previous"):
            assert base64.b64decode(req["previous"]).startswith(status.encode())
        return base64.b64encode(status.encode() + secrets.token_bytes(32)).decode()

    if "payload" in req:
        payload = json.loads(req["payload"])
        assert set(payload) == {"eventId", "name", "timestamp", "data"}
        assert payload["name"] == "inbox.message_created"
        assert payload["eventId"] == req["event"]
        assert payload["timestamp"].endswith("Z")
        assert set(payload["data"]) == {"message_id"}
        assert req["event"] == f'evt_{payload["data"]["message_id"]}_{req["sid"]}'
    else:
        # Previous relay binaries handed the helper individual fields.
        assert "message" in req and "stamp" in req
    status = base64.b64decode(req["sealed"])[:3].decode()
    if status == "410" and Path("hold").exists():
        Path("inflight").touch()
        for _ in range(100):
            if not Path("hold").exists():
                break
            time.sleep(0.05)
        else:
            raise TimeoutError("test did not release the callback")
    return status


print(respond(json.loads(os.environ["CALLBACK_INPUT"])), end="")
