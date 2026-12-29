# Test-only stand-in for the last network hop. The production image excludes it.
import base64
import hmac
import json
import sys
import time
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "webhook"))
import callback


def receive(url, data, headers):
    assert url in ("https://events.example/test", "https://events.example/gone")
    stamp = headers["webhook-timestamp"]
    event = headers["webhook-id"]
    signature = hmac.digest(bytes(32), f"{event}.{stamp}.".encode() + data, "sha256")
    assert headers["webhook-signature"] == "v1," + base64.b64encode(signature).decode()
    obj = json.loads(data)
    if obj.get("type") == "verification":
        return 200, json.dumps({"challenge": obj["challenge"]}).encode()
    assert set(obj["data"]) == {"message_id"}
    assert obj["eventId"] == event
    if url.endswith("/gone"):
        # Let the test renew the subscription while its old delivery is in flight.
        if Path("hold").exists():
            Path("inflight").touch()
            for _ in range(100):
                if not Path("hold").exists():
                    break
                time.sleep(0.05)
            else:
                raise TimeoutError("test did not release the callback")
        return 410, b""
    return 204, b""


if __name__ == "__main__":
    callback.post = receive
    callback.main()
