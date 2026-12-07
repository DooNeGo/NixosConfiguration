"""AWG data and DNS sockets must use the same tunnel binding."""

import contextlib
import io
import tempfile
import unittest
from pathlib import Path

from kinds import awg


class BuildTest(unittest.TestCase):
    def build(self, address="10.8.1.2", dns="10.8.1.1", override=""):
        with tempfile.TemporaryDirectory() as tmp:
            addr_file = Path(tmp) / "address"
            dns_file = Path(tmp) / "dns"
            if address is not None:
                addr_file.write_text(address)
            dns_file.write_text(dns)
            return awg.build(
                {
                    "tag": "awg",
                    "interface": "awg0",
                    "address_file": str(addr_file),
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

    def test_override_takes_priority(self):
        _, dns = self.build(override="10.8.1.53")
        self.assertEqual(dns["server"], "10.8.1.53")

    def test_absent_or_invalid_address_or_dns_keeps_the_block_outbound(self):
        for address, dns in ((None, "10.8.1.1"), ("10.8.1", "10.8.1.1"), ("10.8.1.2", ""), ("10.8.1.2", "::1")):
            with self.subTest(address=address, dns=dns):
                self.assertIsNone(self.build(address, dns))

    def test_invalid_dns_names_the_tunnel_on_stderr(self):
        with contextlib.redirect_stderr(io.StringIO()) as stderr:
            self.assertIsNone(self.build(dns=""))
        self.assertIn("awg awg:", stderr.getvalue())
        self.assertIn("dnsServer", stderr.getvalue())


if __name__ == "__main__":
    unittest.main()
