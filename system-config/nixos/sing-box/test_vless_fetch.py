"""Tests for vless-fetch.sh with synthetic data and fake keys."""

import base64
import json
import os
import shutil
import subprocess
import tempfile
import unittest
from pathlib import Path

HERE = Path(__file__).resolve().parent
RESOLVE = HERE / "kinds" / "vless-fetch.sh"
UUID = "11111111-2222-3333-4444-555555555555"


@unittest.skipUnless(shutil.which("bash") and shutil.which("sing-box"), "bash and sing-box are needed")
class ResolveCredentialTest(unittest.TestCase):
    def env(self, tmp):
        config = tmp / "static.json"
        config.write_text(
            json.dumps(
                {
                    "dns": {"servers": [{"type": "local", "tag": "dns-local"}], "rules": []},
                    "outbounds": [
                        {"type": "block", "tag": "awg"},
                        {"type": "block", "tag": "credits"},
                    ],
                    "route": {
                        "default_domain_resolver": "dns-local",
                        "final": "credits",
                        "rules": [],
                    },
                }
            )
        )
        instances = tmp / "instances.json"
        instances.write_text(json.dumps([{"type": "vless", "tag": "credits", "credential": "credits-key"}]))
        return {
            **os.environ,
            "PATH": f"{tmp}:{os.environ['PATH']}",
            "SING_BOX_VLESS_TAG": "credits",
            "SING_BOX_VLESS_CREDENTIAL_FILE": str(tmp / "credential"),
            "SING_BOX_VLESS_KEY_FILE": str(tmp / "key"),
            "SING_BOX_STATIC_CONFIG": str(config),
            "SING_BOX_INSTANCES": str(instances),
            "SING_BOX_GENERATOR": str(HERE / "generate-config.py"),
        }

    def test_retry_only_without_a_stored_key(self):
        with tempfile.TemporaryDirectory() as directory:
            tmp = Path(directory)
            link = f"vless://{UUID}@host.test:443?type=tcp\n"
            (tmp / "credential").write_text("https://sub.example.test/list\n")
            (tmp / "curl").write_text('#!/bin/sh\nprintf "%s\\n" "$*" >> calls\nexit 22\n')
            (tmp / "curl").chmod(0o755)
            env = self.env(tmp)

            def fetch():
                return subprocess.run(["bash", str(RESOLVE)], cwd=tmp, env=env, capture_output=True, check=False)

            self.assertEqual(fetch().returncode, 1)
            calls = (tmp / "calls").read_text().splitlines()
            self.assertEqual(len(calls), 2)
            self.assertTrue(all("--retry 2 --retry-delay 5 --retry-all-errors" in call for call in calls))
            self.assertFalse((tmp / "key").exists())
            (tmp / "key").write_text(link)
            (tmp / "calls").unlink()
            self.assertEqual(fetch().returncode, 1)
            self.assertNotIn("--retry", (tmp / "calls").read_text())
            self.assertEqual((tmp / "key").read_text(), link)

    def test_subscription_and_changed_key(self):
        link = f"vless://{UUID}@host.test:443?type=tcp"
        with tempfile.TemporaryDirectory() as directory:
            tmp = Path(directory)
            curl = tmp / "curl"
            curl.write_text("""#!/bin/sh
printf '%s\\n' "$*" >> "$CALLS"
case "$*" in
  *--doh-url*) printf '%s\\n' "$BODY" ;;
  *) [ "${FAIL_FIRST:-0}" = 0 ] && printf '%s\\n' "$BODY" ;;
esac
""")
            ctl = tmp / "systemctl"
            ctl.write_text('#!/bin/sh\nprintf "%s\\n" "$1" >> "$RESTARTS"\n')
            curl.chmod(0o755)
            ctl.chmod(0o755)
            (tmp / "credential").write_text("https://sub.example.test:8443/list\n")
            env = {
                **self.env(tmp),
                "SING_BOX_VLESS_SERVICE": "sing-box-test.service",
                "CALLS": str(tmp / "calls"),
                "RESTARTS": str(tmp / "restarts"),
                "BODY": link,
            }
            for body, fail in (
                (link, "0"),
                (base64.b64encode(link.encode()).decode(), "0"),
                (link + "#new", "1"),
            ):
                env.update(BODY=body, FAIL_FIRST=fail)
                result = subprocess.run(
                    ["bash", str(RESOLVE)],
                    env=env,
                    capture_output=True,
                    text=True,
                    check=False,
                )
                self.assertEqual(result.returncode, 0, result.stderr)
            self.assertEqual((tmp / "key").read_text(), link + "#new\n")
            self.assertEqual((tmp / "restarts").read_text().splitlines(), ["restart", "try-restart"])
            self.assertIn("--doh-url https://1.1.1.1/dns-query", (tmp / "calls").read_text())

    def test_invalid_update_and_restart_failure_keep_working_key(self):
        link = f"vless://{UUID}@host.test:443?type=tcp"
        with tempfile.TemporaryDirectory() as directory:
            tmp = Path(directory)
            (tmp / "credential").write_text(link + "#new\n")
            (tmp / "key").write_text(link + "\n")
            ctl = tmp / "systemctl"
            ctl.write_text('#!/bin/sh\nprintf "restart\\n" >> "$RESTARTS"\n[ -e "$ALLOW" ]\n')
            ctl.chmod(0o755)
            env = {
                **self.env(tmp),
                "SING_BOX_VLESS_SERVICE": "sing-box-test.service",
                "RESTARTS": str(tmp / "restarts"),
                "ALLOW": str(tmp / "allow"),
            }

            def fetch():
                return subprocess.run(
                    ["bash", str(RESOLVE)],
                    env=env,
                    capture_output=True,
                    text=True,
                    check=False,
                )

            bad_links = (
                link.replace("type=tcp", "type=grpc"),
                link.replace(":443", ":0"),
                link + "&security=reality&pbk=short",
            )
            for bad_link in bad_links:
                with self.subTest(bad_link=bad_link):
                    (tmp / "credential").write_text(bad_link)
                    result = fetch()
                    self.assertNotEqual(result.returncode, 0)
                    self.assertNotIn(bad_link, result.stderr)
                    self.assertEqual((tmp / "key").read_text(), link + "\n")
                    self.assertFalse((tmp / "restarts").exists())
            (tmp / "credential").write_text(link + "#new\n")
            self.assertNotEqual(fetch().returncode, 0)
            (tmp / "allow").touch()
            self.assertEqual(fetch().returncode, 0)
            self.assertEqual(fetch().returncode, 0)
            self.assertEqual((tmp / "restarts").read_text().splitlines(), ["restart", "restart"])
            self.assertEqual((tmp / "key").read_text(), link + "#new\n")

    def run_resolve(self, text):
        with tempfile.TemporaryDirectory() as tmp:
            tmp = Path(tmp)
            (tmp / "credential").write_text(text)
            env = self.env(tmp)
            result = subprocess.run(
                ["bash", str(RESOLVE)],
                env=env,
                capture_output=True,
                text=True,
                check=False,
            )
            key = tmp / "key"
            return result, key.read_text() if key.exists() else None

    def test_a_vless_link_still_passes_through(self):
        link = "vless://" + UUID + "@198.51.100.9:443?type=tcp&security=tls"
        result, key = self.run_resolve(link + "\n")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(key, link + "\n")


if __name__ == "__main__":
    unittest.main()
