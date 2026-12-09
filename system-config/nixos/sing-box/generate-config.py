#!/usr/bin/env python3
"""Fill the static sing-box settings with the available tunnel credentials."""

import argparse
import json
import os
import tempfile
from pathlib import Path

from kinds import awg, vless


def replace_placeholder(config, outbound):
    config["outbounds"][config["outbounds"].index({"type": "block", "tag": outbound["tag"]})] = outbound


def resolve_before_route(config, outbound):
    """An ICMP flow is matched before it exists, so a Fake-IP name needs its addresses from a resolve action first.
    TCP and UDP keep resolving in the outbound's own domain_resolver, once per connection."""
    tag = outbound["tag"]
    resolve = {"action": "resolve", **outbound["domain_resolver"]}
    rules = []
    for rule in config["route"]["rules"]:
        if rule.get("action") == "route" and rule.get("outbound") == tag:
            match = {key: value for key, value in rule.items() if key not in ("action", "outbound")}
            rules.append({**match, "network": ["icmp"], **resolve})
        rules.append(rule)
    config["route"]["rules"] = rules


MISSING_FAMILY = {"ipv4_only": "AAAA", "ipv6_only": "A"}


def split_dns_rule(suffix, query_type, **action):
    return {"inbound": ["split-dns"], "domain_suffix": [suffix], "query_type": [query_type], **action}


def empty_missing_family_answers(config, missing):
    """A name routed to a one-family tunnel gets an empty answer for the other family, so ping and other clients that
    take the first address use the family the tunnel has. missing maps a tunnel to the query type it cannot serve.
    The route rules run from the most specific suffix, so the DNS rules follow them; a more specific suffix of a tunnel
    that has the family is passed on to Fake-IP before the broader suffix of the one-family tunnel can empty it."""
    domain_rules = [
        (suffix, rule["outbound"])
        for rule in config["route"]["rules"]
        if rule.get("action") == "route"
        for suffix in rule.get("domain_suffix", [])
    ]
    rules = []
    for suffix, tag in domain_rules:
        own = missing.get(tag)
        if own:
            rules.append(split_dns_rule(suffix, own, action="predefined", rcode="NOERROR"))
        for family in set(missing.values()) - {own}:
            if any(suffix.endswith("." + outer) for outer, other in domain_rules if missing.get(other) == family):
                rules.append(split_dns_rule(suffix, family, action="route", server="dns-fakeip"))
    config["dns"]["rules"][0:0] = rules


def answer_data_types_empty(config, tag):
    """Without the tunnel's DNS server its TXT, MX and SRV rules answer empty, as for a tunnel that has none."""
    for rule in config["dns"]["rules"]:
        if rule.get("server") == f"dns-{tag}":
            del rule["server"]
            rule.update(action="predefined", rcode="NOERROR")


def build_config(config, instances, env, candidate=None):
    """Fill each instance's placeholder; the candidate key belongs to the VLESS instance named by SING_BOX_VLESS_TAG."""
    credentials = Path(env.get("CREDENTIALS_DIRECTORY", "/run/credentials/sing-box.service"))
    candidate_used = False
    missing = {}
    for instance in instances:
        tag = instance["tag"]
        if instance["type"] == "amneziawg":
            settings = awg.build(instance)
            if settings:
                outbound, dns = settings
                config["dns"]["servers"].append(dns)
                replace_placeholder(config, outbound)
                resolve_before_route(config, outbound)
                family = MISSING_FAMILY.get(outbound["domain_resolver"].get("strategy"))
                if family:
                    missing[tag] = family
            else:
                answer_data_types_empty(config, tag)
        elif instance["type"] == "vless":
            is_candidate = bool(candidate) and tag == env.get("SING_BOX_VLESS_TAG")
            key_file = candidate if is_candidate else credentials / instance["credential"]
            try:
                link = key_file.read_text(encoding="utf-8").strip()
            except FileNotFoundError:
                if is_candidate:
                    raise
                link = ""
            if link or is_candidate:
                replace_placeholder(config, vless.build_outbound(link, tag))
                candidate_used = candidate_used or is_candidate
    if candidate and not candidate_used:
        raise SystemExit("the candidate key matches no VLESS instance")
    empty_missing_family_answers(config, missing)
    return config


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--candidate", type=Path)
    parser.add_argument("--output", type=Path, default=Path("/run/sing-box/config.json"))
    args = parser.parse_args()
    with Path(os.environ["SING_BOX_STATIC_CONFIG"]).open(encoding="utf-8") as static:
        config = json.load(static)
    with Path(os.environ["SING_BOX_INSTANCES"]).open(encoding="utf-8") as instances:
        config = build_config(config, json.load(instances), os.environ, args.candidate)
    with tempfile.NamedTemporaryFile(mode="w", encoding="utf-8", dir=args.output.parent, delete_on_close=False) as tmp:
        json.dump(config, tmp, indent=2)
        tmp.flush()
        os.replace(tmp.name, args.output)
        # NamedTemporaryFile removes the original name after it has moved.


if __name__ == "__main__":
    main()
