"""AWG data and DNS sockets must use the same tunnel binding."""

import contextlib
import io
import tempfile
import unittest
from pathlib import Path

from kinds import awg


class BuildTest(unittest.TestCase):
    def build(self, address="10.8.1.2", dns="10.8.1.1", override="", address6=""):
        with tempfile.TemporaryDirectory() as tmp:
            addr_file = Path(tmp) / "address"
            dns_file = Path(tmp) / "dns"
            if address is not None:
                addr_file.write_text(address)
            (Path(tmp) / "address6").write_text(address6)
            dns_file.write_text(dns)
            return awg.build(
                {
                    "tag": "awg",
                    "interface": "awg0",
                    "address_file": str(addr_file),
                    "address6_file": str(Path(tmp) / "address6"),
                    "dns_file": str(dns_file),
                    "dns_server": override,
                }
            )

    def test_binds_data_and_dns_to_tunnel(self):
        outbound, dns = self.build()
        for socket in (outbound, dns):
            self.assertEqual((socket["bind_interface"], socket["inet4_bind_address"]), ("awg0", "10.8.1.2"))
        self.assertEqual(outbound["domain_resolver"]["server"], dns["tag"])
        self.assertEqual(dns["server"], "10.8.1.1")

    def test_resolver_follows_the_families_of_the_profile(self):
        self.assertEqual(self.build()[0]["domain_resolver"]["strategy"], "ipv4_only")
        self.assertEqual(self.build("", "fd00::1", address6="fd00::2")[0]["domain_resolver"]["strategy"], "ipv6_only")
        outbound, dns = self.build(address6="fd00::2")
        self.assertNotIn("strategy", outbound["domain_resolver"])
        for socket in (outbound, dns):
            self.assertEqual((socket["inet4_bind_address"], socket["inet6_bind_address"]), ("10.8.1.2", "fd00::2"))

    def test_override_takes_priority(self):
        _, dns = self.build(override="10.8.1.53")
        self.assertEqual(dns["server"], "10.8.1.53")

    def test_absent_or_invalid_address_or_dns_keeps_the_block_outbound(self):
        cases = (
            (None, "10.8.1.1"),
            ("10.8.1", "10.8.1.1"),
            ("10.8.1.2", ""),
            ("10.8.1.2", "fd00::1"),
            ("", "10.8.1.1"),
            ("", ""),
        )
        for address, dns in cases:
            with self.subTest(address=address, dns=dns):
                self.assertIsNone(self.build(address, dns))

    def test_missing_dns_names_the_tunnel_and_the_option_on_stderr(self):
        with contextlib.redirect_stderr(io.StringIO()) as stderr:
            self.assertIsNone(self.build(dns=""))
        self.assertIn("awg awg: the profile has no DNS server of a family it has an address for", stderr.getvalue())
        self.assertIn("dnsServer", stderr.getvalue())


if __name__ == "__main__":
    unittest.main()
