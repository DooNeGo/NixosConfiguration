"""Tests for kinds/vless.py with a fake link."""

import unittest

from kinds import vless

UUID = "11111111-2222-3333-4444-555555555555"
REALITY = (
    f"vless://{UUID}@Example.test:8443?type=tcp&security=reality&sni=cdn.example.test"
    "&fp=firefox&pbk=KEY&sid=ab12&flow=xtls-rprx-vision#name"
)
WS = f"vless://{UUID}@h.example.test:443?type=ws&security=tls&path=%2Fws&host=x.test&ed=2048&flow=xtls-rprx-vision"


class ParseTest(unittest.TestCase):
    def test_fields(self):
        uuid, host, port, params = vless.parse_vless(REALITY)
        self.assertEqual((uuid, host, port), (UUID, "example.test", 8443))
        self.assertEqual(vless.q(params, "sid"), "ab12")
        self.assertIsNone(vless.q(params, "missing"))

    def test_ipv6_and_default_port(self):
        _, host, port, _ = vless.parse_vless(f"vless://{UUID}@[2001:db8::1]")
        self.assertEqual((host, port), ("2001:db8::1", 443))

    def test_missing_separator(self):
        with self.assertRaises(SystemExit):
            vless.parse_vless("vless://no-at-sign")

    def test_invalid_port(self):
        with self.assertRaisesRegex(SystemExit, "^malformed VLESS host or port$"):
            vless.parse_vless(f"vless://{UUID}@h.example.test:99999")


class OutboundTest(unittest.TestCase):
    def test_reality(self):
        out = vless.build_outbound(REALITY, "credits")
        self.assertEqual(out["server_port"], 8443)
        self.assertEqual(out["flow"], "xtls-rprx-vision")
        self.assertEqual(out["tls"]["utls"]["fingerprint"], "firefox")
        self.assertEqual(out["tls"]["reality"]["short_id"], "ab12")
        self.assertNotIn("transport", out)

    def test_ws_drops_flow(self):
        out = vless.build_outbound(WS, "credits")
        self.assertNotIn("flow", out)
        self.assertEqual(
            out["transport"], {"type": "ws", "path": "/ws", "headers": {"Host": "x.test"}, "max_early_data": 2048}
        )

    def test_ws_path_with_at_sign_utf8_and_plus(self):
        out = vless.build_outbound(WS.replace("%2Fws", "/caf%C3%A9@edge+one"), "credits")
        self.assertEqual(out["server"], "h.example.test")
        self.assertEqual(out["transport"]["path"], "/caf\N{LATIN SMALL LETTER E WITH ACUTE}@edge+one")

    def test_unknown_security_is_refused(self):
        with self.assertRaisesRegex(SystemExit, "unsupported VLESS security mode"):
            vless.build_outbound(WS.replace("security=tls", "security=typo"), "credits")

    def test_unsupported_transport_is_rejected(self):
        for transport in ("http", "httpupgrade", "grpc"):
            with self.subTest(transport=transport), self.assertRaisesRegex(SystemExit, "unsupported VLESS transport"):
                vless.build_outbound(f"vless://{UUID}@host:443?type={transport}", "credits")

    def test_raw_is_tcp(self):
        self.assertNotIn("transport", vless.build_outbound(REALITY.replace("type=tcp", "type=raw"), "credits"))


if __name__ == "__main__":
    unittest.main()
