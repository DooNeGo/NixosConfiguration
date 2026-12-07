"""Build the AWG egress and its DNS transport from the prepared profile."""

import sys
from ipaddress import IPv4Address
from pathlib import Path


def build(instance):
    try:
        address = str(IPv4Address(Path(instance["address_file"]).read_text().strip()))
        dns = instance["dns_server"] or Path(instance["dns_file"]).read_text().strip()
        dns = str(IPv4Address(dns))
    except FileNotFoundError:
        return None
    except ValueError as error:
        print(
            f"awg {instance['tag']}: {error}; "
            "the profile needs an IPv4 DNS line or dnsServer must be set, the tunnel stays blocked",
            file=sys.stderr,
        )
        return None

    tag = instance["tag"]
    binding = {"bind_interface": instance["interface"], "inet4_bind_address": address}
    outbound = {
        "type": "direct",
        "tag": tag,
        **binding,
        "domain_resolver": {"server": f"dns-{tag}", "strategy": "ipv4_only", "disable_cache": True},
    }
    return outbound, {"type": "udp", "tag": f"dns-{tag}", "server": dns, **binding}
