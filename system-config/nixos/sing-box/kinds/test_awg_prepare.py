"""awg-prepare.py turns the provider's wg-quick profile into the one awg-quick runs."""

import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

PREPARE = Path(__file__).with_name("awg-prepare.py")
CONF = """[Interface]
PrivateKey = c2VjcmV0
Address = fd00::2/128, 10.8.1.2/32
DNS = fd00::1, 1.1.1.1, 1.0.0.1
Jc = 4
I1 = <b 0xdead>
PostUp = touch /tmp/pwned   # hooks must not run as root
Table = off
FwMark = 0x1

[Peer]
PublicKey = cHVibGlj
AllowedIPs = 0.0.0.0/0, ::/0
Endpoint = 198.51.100.1:51820
"""


class PrepareTest(unittest.TestCase):
    def run_prepare(self, text):
        with tempfile.TemporaryDirectory() as tmp:
            addr, addr6, dns = Path(tmp, "address"), Path(tmp, "address6"), Path(tmp, "dns")
            profile = Path(tmp, "profile")
            profile.write_text(text)
            result = subprocess.run(
                [sys.executable, "-B", str(PREPARE), str(profile), "--table", "51820", "--mark", "21299200"]
                + ["--address4", str(addr), "--address6", str(addr6), "--dns", str(dns)],
                capture_output=True,
                text=True,
                check=False,
            )
            files = [f.read_text() if f.exists() else None for f in (addr, addr6, dns)]
            return result, *files

    def test_profile_is_rewritten_for_a_private_table_and_the_router_mark(self):
        result, addr, addr6, dns = self.run_prepare(CONF)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(
            result.stdout,
            "[Interface]\nTable = 51820\nFwMark = 21299200\nAddress = 10.8.1.2/32, fd00::2/128\n"
            "PrivateKey = c2VjcmV0\nJc = 4\nI1 = <b 0xdead>\n\n"
            "[Peer]\nPublicKey = cHVibGlj\nEndpoint = 198.51.100.1:51820\nAllowedIPs = 0.0.0.0/0, ::/0\n",
        )
        self.assertEqual((addr, addr6, dns), ("10.8.1.2\n", "fd00::2\n", "1.1.1.1\n"))

    def test_a_family_the_profile_lacks_gets_no_address_and_no_route(self):
        result, addr, addr6, dns = self.run_prepare(CONF.replace("fd00::2/128, ", ""))
        self.assertIn("Address = 10.8.1.2/32\n", result.stdout)
        self.assertIn("AllowedIPs = 0.0.0.0/0\n", result.stdout)
        self.assertEqual((addr, addr6), ("10.8.1.2\n", "\n"))
        only6 = CONF.replace("10.8.1.2/32", "").replace("fd00::2/128, ", "fd00::2/128")
        result, addr, addr6, dns = self.run_prepare(only6)
        self.assertIn("Address = fd00::2/128\n", result.stdout)
        self.assertIn("AllowedIPs = ::/0\n", result.stdout)
        self.assertEqual((addr, addr6, dns), ("\n", "fd00::2\n", "fd00::1\n"))

    def test_a_profile_without_dns_leaves_the_dns_file_empty(self):
        result, _, _, dns = self.run_prepare(CONF.replace("DNS = fd00::1, 1.1.1.1, 1.0.0.1\n", ""))
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(dns, "\n")

    def test_ipv6_needs_its_default_route_in_the_profile(self):
        result, addr, addr6, _ = self.run_prepare(
            CONF.replace("AllowedIPs = 0.0.0.0/0, ::/0", "AllowedIPs = 0.0.0.0/0")
        )
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("Address = 10.8.1.2/32\n", result.stdout)
        self.assertIn("AllowedIPs = 0.0.0.0/0\n", result.stdout)
        self.assertEqual((addr, addr6), ("10.8.1.2\n", "\n"))

    def test_the_ipv6_default_route_counts_however_it_is_written(self):
        for routes in ("::0/0", "::/1, 8000::/1,"):
            with self.subTest(routes):
                result, _, addr6, _ = self.run_prepare(CONF.replace("::/0", routes))
                self.assertEqual((result.stderr, addr6), ("", "fd00::2\n"))

    def test_a_trailing_comma_in_address_is_ignored(self):
        result, addr, _, _ = self.run_prepare(CONF.replace("10.8.1.2/32", "10.8.1.2/32,"))
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(addr, "10.8.1.2\n")

    def test_a_dns_search_domain_is_no_server(self):
        result, _, _, dns = self.run_prepare(CONF.replace("DNS = fd00::1, ", "DNS = example.com, "))
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(dns, "1.1.1.1\n")

    def test_bad_profiles_fail_without_files(self):
        cases = {
            "two peers": CONF + "\n[Peer]\nPublicKey = x\nAllowedIPs = 0.0.0.0/0\n",
            "no AllowedIPs": CONF.replace("AllowedIPs = 0.0.0.0/0, ::/0\n", ""),
            "no address": CONF.replace("Address = fd00::2/128, 10.8.1.2/32\n", ""),
            "not an address": CONF.replace("10.8.1.2/32", "999.8.1.2/32"),
            "not a network": CONF.replace("::/0", "everything"),
            "line without =": CONF + "garbage\n",
            "unknown section": CONF + "[Extra]\n",
        }
        for name, text in cases.items():
            with self.subTest(name):
                result, addr, _, dns = self.run_prepare(text)
                self.assertEqual(result.returncode, 1)
                self.assertIn("awg-prepare:", result.stderr)
                self.assertEqual(addr, None)


if __name__ == "__main__":
    unittest.main()
