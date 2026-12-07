"""awg-prepare.awk turns the provider's wg-quick profile into the one awg-quick runs."""

import shutil
import subprocess
import tempfile
import unittest
from pathlib import Path

PREPARE = Path(__file__).with_name("awg-prepare.awk")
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


@unittest.skipUnless(shutil.which("awk"), "awk is needed")
class PrepareTest(unittest.TestCase):
    def run_prepare(self, text):
        with tempfile.TemporaryDirectory() as tmp:
            addr, dns = Path(tmp, "address"), Path(tmp, "dns")
            result = subprocess.run(
                ["awk", "-v", "table=51820", "-v", "mark=21299200", "-v", f"addr={addr}", "-v", f"dns={dns}"]
                + ["-f", str(PREPARE)],
                input=text,
                capture_output=True,
                text=True,
                check=False,
            )
            files = [f.read_text() if f.exists() else None for f in (addr, dns)]
            return result, *files

    def test_profile_is_rewritten_for_a_private_table_and_the_router_mark(self):
        result, addr, dns = self.run_prepare(CONF)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(
            result.stdout,
            "[Interface]\nTable = 51820\nFwMark = 21299200\nAddress = 10.8.1.2/32\n"
            "PrivateKey = c2VjcmV0\nJc = 4\nI1 = <b 0xdead>\n\n"
            "[Peer]\nPublicKey = cHVibGlj\nAllowedIPs = 0.0.0.0/0\nEndpoint = 198.51.100.1:51820\n",
        )
        self.assertEqual((addr, dns), ("10.8.1.2\n", "1.1.1.1\n"))

    def test_a_profile_without_dns_leaves_the_dns_file_empty(self):
        result, _, dns = self.run_prepare(CONF.replace("DNS = fd00::1, 1.1.1.1, 1.0.0.1\n", ""))
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(dns, "\n")

    def test_bad_profiles_fail_without_files(self):
        cases = {
            "two peers": CONF + "\n[Peer]\nPublicKey = x\nAllowedIPs = 0.0.0.0/0\n",
            "no AllowedIPs": CONF.replace("AllowedIPs = 0.0.0.0/0, ::/0\n", ""),
            "no IPv4 address": CONF.replace("10.8.1.2/32", "fd00::3/128"),
            "line without =": CONF + "garbage\n",
            "unknown section": CONF + "[Extra]\n",
        }
        for name, text in cases.items():
            with self.subTest(name):
                result, addr, dns = self.run_prepare(text)
                self.assertEqual(result.returncode, 1)
                self.assertIn("awg-prepare:", result.stderr)
                self.assertEqual(addr, None)


if __name__ == "__main__":
    unittest.main()
