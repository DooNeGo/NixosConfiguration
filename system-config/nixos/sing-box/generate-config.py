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


def build_config(config, instances, env, candidate=None):
    """Fill each instance's placeholder; the candidate key belongs to the VLESS instance named by SING_BOX_VLESS_TAG."""
    credentials = Path(env.get("CREDENTIALS_DIRECTORY", "/run/credentials/sing-box.service"))
    candidate_used = False
    for instance in instances:
        tag = instance["tag"]
        if instance["type"] == "amneziawg":
            settings = awg.build(instance)
            if settings:
                outbound, dns = settings
                config["dns"]["servers"].append(dns)
                replace_placeholder(config, outbound)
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
