"""Build the AWG egress and its DNS transport from the prepared profile."""

import sys
from ipaddress import IPv4Address, IPv6Address
from pathlib import Path


def read_address(path, family):
    text = Path(path).read_text().strip()
    return str(family(text)) if text else None


def build(instance):
    tag = instance["tag"]
    try:
        address4 = read_address(instance["address_file"], IPv4Address)
        address6 = read_address(instance["address6_file"], IPv6Address)
        dns = instance["dns_server"] or Path(instance["dns_file"]).read_text().strip()
        if not dns:
            raise ValueError("the profile has no DNS server of a family it has an address for and dnsServer is not set")
        dns_is_v6 = ":" in dns
        dns = str(IPv6Address(dns) if dns_is_v6 else IPv4Address(dns))
        if not (address6 if dns_is_v6 else address4):
            raise ValueError(f"the DNS server {dns} has no tunnel address of its family")
    except FileNotFoundError:
        return None
    except ValueError as error:
        print(
            f"awg {tag}: {error}; "
            "the profile needs a DNS line of a family it has an address for, or dnsServer must be set; "
            "the tunnel stays blocked",
            file=sys.stderr,
        )
        return None

    binding = {"bind_interface": instance["interface"]}
    if address4:
        binding["inet4_bind_address"] = address4
    if address6:
        binding["inet6_bind_address"] = address6
    resolver = {"server": f"dns-{tag}"}
    if not address6:
        resolver["strategy"] = "ipv4_only"
    elif not address4:
        resolver["strategy"] = "ipv6_only"
    outbound = {"type": "direct", "tag": tag, **binding, "domain_resolver": resolver}
    return outbound, {"type": "udp", "tag": f"dns-{tag}", "server": dns, **binding}
