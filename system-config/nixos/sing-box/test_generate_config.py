"""The credential renderer replaces only the outbounds whose inputs exist."""

import importlib.util
import tempfile
import unittest
from pathlib import Path

spec = importlib.util.spec_from_file_location("generate_config", Path(__file__).with_name("generate-config.py"))
generator = importlib.util.module_from_spec(spec)
spec.loader.exec_module(generator)


class GenerateConfigTest(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.directory = Path(tmp.name)
        self.config = {
            "inbounds": [{"type": "tun", "tag": "tun-in"}],
            "outbounds": [{"type": "block", "tag": tag} for tag in ("awg", "credits", "tailnet-exit")],
            "dns": {"servers": [{"type": "local", "tag": "dns-local"}]},
        }
        self.instances = [
            {
                "type": "amneziawg",
                "tag": "awg",
                "interface": "awg0",
                "address_file": str(self.directory / "address"),
                "dns_file": str(self.directory / "dns"),
                "dns_server": "",
            },
            {"type": "vless", "tag": "credits", "credential": "credits-key"},
        ]
        self.env = {"CREDENTIALS_DIRECTORY": tmp.name, "SING_BOX_VLESS_TAG": "credits"}

    def test_startup_with_no_credentials(self):
        result = generator.build_config(self.config, self.instances, self.env)
        self.assertEqual([o["type"] for o in result["outbounds"]], ["block", "block", "block"])
        self.assertEqual(result["inbounds"], [{"type": "tun", "tag": "tun-in"}])

    def test_vless_candidate_changes_only_credits(self):
        (self.directory / "address").write_text("10.8.1.2\n")
        (self.directory / "dns").write_text("10.8.1.1\n")
        key = self.directory / "candidate"
        key.write_text("vless://11111111-2222-3333-4444-555555555555@192.0.2.1:443?security=none\n")
        result = generator.build_config(self.config, self.instances, self.env, key)
        self.assertEqual([o["type"] for o in result["outbounds"]], ["direct", "vless", "block"])
        self.assertEqual(result["dns"]["servers"][1]["tag"], "dns-awg")

    def test_empty_candidate_is_rejected(self):
        key = self.directory / "candidate"
        key.touch()
        with self.assertRaises(SystemExit):
            generator.build_config(self.config, self.instances, self.env, key)

    def test_candidate_of_an_unknown_tag_is_rejected(self):
        key = self.directory / "candidate"
        key.write_text("vless://11111111-2222-3333-4444-555555555555@192.0.2.1:443?security=none\n")
        with self.assertRaises(SystemExit):
            generator.build_config(self.config, self.instances, {**self.env, "SING_BOX_VLESS_TAG": "other"}, key)

    def test_each_vless_instance_reads_its_own_credential(self):
        self.config["outbounds"].append({"type": "block", "tag": "second"})
        self.instances.append({"type": "vless", "tag": "second", "credential": "second-key"})
        link = "vless://11111111-2222-3333-4444-555555555555@192.0.2.1:443?security=none\n"
        (self.directory / "second-key").write_text(link)
        result = generator.build_config(self.config, self.instances, self.env)
        self.assertEqual([o["type"] for o in result["outbounds"]], ["block", "block", "block", "vless"])
