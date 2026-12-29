"""Offline checks for callback safety. Run with /usr/bin/python3."""

import base64
import sys
import unittest
from pathlib import Path
from unittest.mock import patch

from cryptography.exceptions import InvalidTag

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "webhook"))
import callback


class Delivery(unittest.TestCase):
    def test_reject_unsafe_targets(self):
        for address in (
            "127.0.0.1",
            "169.254.169.254",
            "10.0.0.1",
            "0.0.0.0",
            "::",
            "::1",
            "::ffff:127.0.0.1",
            "fc00::1",
            "fe80::1",
            "224.0.0.1",
        ):
            self.assertFalse(callback.public_address(address))
        for url in (
            "http://example.com",
            "https://user@example.com",
            "https://h/#key",
            "https://h:1234",
            "https://h/\npath",
        ):
            with self.assertRaises(ValueError):
                callback.endpoint(url)
        answers = [(2, 1, 0, "", (ip, 443)) for ip in ("1.1.1.1", "127.0.0.1")]
        with patch.object(callback.socket, "getaddrinfo", return_value=answers):
            with self.assertRaises(ValueError):
                callback.post("https://example.com", b"", {})

    def test_challenge_and_rotation(self):
        def secret(n):
            return "whsec_" + base64.b64encode(bytes([n]) * 32).decode()

        request = dict(sid="sid", verify=dict(url="https://example.com", secret=secret(1)))
        key = bytes(32)
        with patch.object(callback, "post") as post:
            for status in (302, 200):
                post.return_value = (status, b'{"challenge":"wrong"}')
                with self.assertRaises(ValueError):
                    callback.execute(request, key)
            post.side_effect = lambda url, data, headers: (200, data)
            request["previous"] = callback.execute(request, key)
            request["verify"]["secret"] = secret(2)
            sealed = callback.execute(request, key)
            # The encrypted callback is bound to its subscription.
            with self.assertRaises(InvalidTag):
                callback.execute(dict(sid="other", sealed=sealed), key)
            result = callback.execute(
                dict(sid="sid", sealed=sealed, event="evt", stamp="now", message="m"), key
            )
            self.assertEqual(result, "200")
            self.assertEqual(len(post.call_args.args[2]["webhook-signature"].split()), 2)
            now = callback.time.time()
            with patch.object(callback.time, "time", return_value=now + 301):
                callback.execute(
                    dict(sid="sid", sealed=sealed, event="evt", stamp="now", message="m"), key
                )
            self.assertEqual(len(post.call_args.args[2]["webhook-signature"].split()), 1)


if __name__ == "__main__":
    unittest.main()
