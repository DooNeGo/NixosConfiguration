"""Turn the provider's wg-quick profile into the one awg-quick runs.

The result has a private route table, the first address and a default route of each family the profile has, no DNS and
no hooks. The address files get the tunnel addresses (empty for a missing family) and the DNS file the first DNS
server of a family the profile has an address for, which sing-box reads. --mark is the FwMark of the kernel
transport, so the guard accepts it.
"""

import argparse
import contextlib
import re
import sys
from ipaddress import collapse_addresses, ip_address, ip_interface, ip_network
from pathlib import Path

DROPPED_KEYS = {"table", "fwmark", "preup", "postup", "predown", "postdown", "saveconfig"}


class ProfileError(Exception):
    pass


def parse(text):
    """Return the interface and peer lines to keep, the addresses, the DNS servers and the AllowedIPs entries."""
    kept = {"interface": [], "peer": []}
    addresses, dns, routes, allowed = [], [], [], 0
    sections = {"interface": 0, "peer": 0}
    section = None
    for raw in text.splitlines():
        line = re.sub(r"[ \t]*#.*$", "", raw).strip()
        if not line:
            continue
        if line.startswith("["):
            section = re.sub(r"[\[\] ]", "", line).lower()
            if section not in sections:
                raise ProfileError(f"unexpected section [{section}]")
            sections[section] += 1
            continue
        if section is None:
            raise ProfileError("a line outside of a section")
        if "=" not in line:
            raise ProfileError("a line without =")
        key, value = (part.strip() for part in line.split("=", 1))
        key = key.lower()
        if section == "peer" and key == "allowedips":
            allowed += 1
            routes += [part.strip() for part in value.split(",")]
        elif section == "interface" and key == "address":
            addresses += [part.strip() for part in value.split(",") if part.strip()]
        elif section == "interface" and key == "dns":
            dns += [part for part in re.split(r"[ \t,]+", value) if part]
        elif not (section == "interface" and key in DROPPED_KEYS):
            kept[section].append(line)
    if sections != {"interface": 1, "peer": 1}:
        raise ProfileError("expected exactly one [Interface] and one [Peer]")
    if allowed != 1:
        raise ProfileError("expected exactly one AllowedIPs line")
    return kept, addresses, dns, routes


def first_of_each_family(values, make):
    """The first value of each IP family, as {4: ..., 6: ...}; a value that is no IP address is an error."""
    found = {}
    for value in values:
        try:
            item = make(value)
        except ValueError as error:
            raise ProfileError(str(error)) from error
        found.setdefault(item.version, item)
    return found


def routes_all_ipv6(routes):
    """True when the entries together cover ::/0, however they are written; an entry that is no network is an error."""
    try:
        networks = [ip_network(route, strict=False) for route in routes if route]
    except ValueError as error:
        raise ProfileError(str(error)) from error
    return any(net.prefixlen == 0 for net in collapse_addresses(net for net in networks if net.version == 6))


def prepare(text, table, mark):
    """Return the profile awg-quick runs and the contents of the address4, address6 and DNS files."""
    kept, addresses, dns, routes = parse(text)
    interfaces = first_of_each_family(addresses, ip_interface)
    # IPv4 keeps the full default route the router always forced; IPv6 follows the profile's own routing.
    if not routes_all_ipv6(routes) and interfaces.pop(6, None):
        print("awg-prepare: IPv6 Address ignored: AllowedIPs does not cover ::/0", file=sys.stderr)
    if not interfaces:
        raise ProfileError("no IPv4 Address, and no IPv6 Address with ::/0 in AllowedIPs, in the profile")
    # Tokens that are no IP address (a DNS search domain) are not servers.
    servers = {}
    for value in dns:
        with contextlib.suppress(ValueError):
            servers.setdefault(ip_address(value).version, value)
    defaults = {4: "0.0.0.0/0", 6: "::/0"}
    lines = [
        "[Interface]",
        f"Table = {table}",
        f"FwMark = {mark}",
        "Address = " + ", ".join(str(interfaces[version]) for version in sorted(interfaces)),
        *kept["interface"],
        "",
        "[Peer]",
        *kept["peer"],
        "AllowedIPs = " + ", ".join(defaults[version] for version in sorted(interfaces)),
    ]
    dns_server = servers.get(4) if 4 in interfaces else None
    if dns_server is None and 6 in interfaces:
        dns_server = servers.get(6)
    files = [str(interfaces[version].ip) if version in interfaces else "" for version in (4, 6)]
    return "\n".join(lines) + "\n", [*files, dns_server or ""]


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("profile", type=Path)
    parser.add_argument("--table", required=True)
    parser.add_argument("--mark", required=True)
    parser.add_argument("--address4", required=True, type=Path)
    parser.add_argument("--address6", required=True, type=Path)
    parser.add_argument("--dns", required=True, type=Path)
    args = parser.parse_args()
    try:
        profile, contents = prepare(args.profile.read_text(encoding="utf-8"), args.table, args.mark)
    except ProfileError as error:
        sys.exit(f"awg-prepare: {error}")
    sys.stdout.write(profile)
    for path, content in zip((args.address4, args.address6, args.dns), contents, strict=True):
        path.write_text(content + "\n", encoding="utf-8")


if __name__ == "__main__":
    main()
