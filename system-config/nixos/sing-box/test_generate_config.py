"""The credential renderer replaces only the outbounds whose inputs exist."""

import copy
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
            "dns": {"servers": [{"type": "local", "tag": "dns-local"}], "rules": []},
            "route": {"rules": []},
        }
        self.instances = [
            {
                "type": "amneziawg",
                "tag": "awg",
                "interface": "awg0",
                "address_file": str(self.directory / "address"),
                "address6_file": str(self.directory / "address6"),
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
        (self.directory / "address6").write_text("")
        (self.directory / "dns").write_text("10.8.1.1\n")
        key = self.directory / "candidate"
        key.write_text("vless://11111111-2222-3333-4444-555555555555@192.0.2.1:443?security=none\n")
        result = generator.build_config(self.config, self.instances, self.env, key)
        self.assertEqual([o["type"] for o in result["outbounds"]], ["direct", "vless", "block"])
        self.assertEqual(result["dns"]["servers"][1]["tag"], "dns-awg")

    def test_awg_route_gets_its_resolve_first(self):
        (self.directory / "address").write_text("10.8.1.2\n")
        (self.directory / "address6").write_text("")
        (self.directory / "dns").write_text("10.8.1.1\n")
        match = {"domain_suffix": ["example.com"]}
        self.config["route"] = {"rules": [{**match, "action": "route", "outbound": "awg"}]}
        result = generator.build_config(self.config, self.instances, self.env)
        self.assertEqual(
            result["route"]["rules"],
            [
                {
                    **match,
                    "network": ["icmp"],
                    "action": "resolve",
                    "server": "dns-awg",
                    "strategy": "ipv4_only",
                },
                {**match, "action": "route", "outbound": "awg"},
            ],
        )
        self.assertTrue(
            all(rule["network"] == ["icmp"] for rule in result["route"]["rules"] if rule["action"] == "resolve")
        )

    def test_a_one_family_tunnel_gets_an_empty_answer_for_the_other_family(self):
        (self.directory / "address").write_text("10.8.1.2\n")
        (self.directory / "address6").write_text("")
        (self.directory / "dns").write_text("10.8.1.1\n")
        self.config["route"] = {"rules": [{"domain_suffix": ["example.com"], "action": "route", "outbound": "awg"}]}
        both_families = copy.deepcopy(self.config)
        result = generator.build_config(self.config, self.instances, self.env)
        self.assertEqual(
            result["dns"]["rules"],
            [
                {
                    "inbound": ["split-dns"],
                    "domain_suffix": ["example.com"],
                    "query_type": ["AAAA"],
                    "action": "predefined",
                    "rcode": "NOERROR",
                }
            ],
        )
        (self.directory / "address6").write_text("fd00::2\n")
        result = generator.build_config(both_families, self.instances, self.env)
        self.assertEqual(result["dns"]["rules"], [])

    def test_a_more_specific_suffix_of_another_tunnel_keeps_its_answers(self):
        (self.directory / "address").write_text("10.8.1.2\n")
        (self.directory / "address6").write_text("")
        (self.directory / "dns").write_text("10.8.1.1\n")
        self.config["route"] = {
            "rules": [
                {"domain_suffix": ["a.example.com"], "action": "route", "outbound": "tailnet-exit"},
                {"domain_suffix": ["example.com"], "action": "route", "outbound": "awg"},
            ]
        }
        result = generator.build_config(self.config, self.instances, self.env)
        self.assertEqual(
            [(rule["domain_suffix"], rule["query_type"], rule["action"]) for rule in result["dns"]["rules"]],
            [(["a.example.com"], ["AAAA"], "route"), (["example.com"], ["AAAA"], "predefined")],
        )

    def test_data_types_of_an_awg_tunnel_without_a_profile_answer_empty(self):
        rule = {"inbound": ["split-dns"], "domain_suffix": ["example.com"], "query_type": ["TXT"]}
        self.config["dns"]["rules"] = [{**rule, "action": "route", "server": "dns-awg"}]
        result = generator.build_config(self.config, self.instances, self.env)
        self.assertEqual(result["dns"]["rules"], [{**rule, "action": "predefined", "rcode": "NOERROR"}])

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
