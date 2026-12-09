# sing-box router and Tailscale exit node

The NixOS `sing-box.service` serves the HTTP CONNECT and SOCKS proxy on `127.0.0.1:2080` and the persistent `sbtun-router` TUN. SSH to `gitlab.credits.com` has no proxy setting: it reaches the host through the TUN like any other connection. Systemd-networkd owns the TUN and announces the split DNS listener at `172.19.0.5:5354` to systemd-resolved through the `sbdns-router` dummy link. Sing-box hands out A records from `198.18.0.0/15`, AAAA records from `fd66::/48` and empty responses to other record types for those domains. It recovers the original name when a client connects to a Fake-IP. Ordinary domains use the regular NixOS resolver.

Edit `services.sing-box-router.tunnels` in `system-config/nixos/sing-box-router.nix`. That file holds the host's data: the tunnel names, their domains and the agenix secrets (`age.secrets`), and it imports the module `sing-box.nix`, which `configuration.nix` therefore never lists. The module knows only the three types (`amneziawg`, `vless`, `tailscale`), not the names. A host needs at least one tunnel and may have any number of each type. A name is lowercase letters, digits and dashes; it becomes the outbound tag and the `dns-<name>` server. A VLESS tunnel gets the key file `/etc/sing-box/<name>-key` and the unit `sing-box-vless-fetch-<name>`. The AmneziaWG tunnels, in name order, get the interfaces `awg0`, `awg1`… with the routing tables 51900, 51901…. A Tailscale tunnel with an `exitNode` is an embedded node with its own `hostname` and `stateDirectory` (defaults `nixos-sing-box-<name>` and `tailscale-<name>`; the host keeps the earlier values for its tunnel, because the state holds the node's login). `configFile` is the runtime path of the secret; `credentialSource` is the encrypted file in the store (`config.age.secrets.<x>.file`) and restarts the AmneziaWG units when it changes. The names in the examples below are those of the host.

| Egress | Routing and name resolution |
| --- | --- |
| AmneziaWG | The generator takes the first IPv4 DNS address from the AWG profile or `services.sing-box-router.tunnels.awg.dnsServer`. The DNS and connection sockets both bind to `awg0` and its IPv4 address. The address-specific policy rule selects AWG table 51820. Missing input leaves the AWG destinations blocked. |
| VLESS | The Credits domains go to the server by name. Sing-box resolves only the VLESS server address using NixOS DNS. Missing key leaves the Credits destinations blocked. |
| Embedded Tailscale | `services.sing-box-router.tunnels.tailnet-exit.exitNode` accepts a device name or Tailscale IP. The userspace endpoint has its own identity, `nixos-sing-box`, and state in `/var/lib/sing-box/tailscale-router`. It uses native Tailscale DNS by default. An explicit `services.sing-box-router.tunnels.tailnet-exit.dnsServer` overrides it with a resolver IP reached through the endpoint. |
| Direct | Unmatched mixed-proxy traffic and ordinary traffic from the system and its exit-node clients use the uplink. |

The kernel looks up Fake-IP in table 51821 at priority 5200, ahead of Tailscale's 5210–5270 rules. The TUN subnets (`172.19.0.0/30`, `fd65::/126`) use the same rule: sing-box's system TCP stack hands each connection back to the kernel from them, and with a Tailscale exit node the IPv6 reverse path check stops at Tailscale's throw route for that subnet and drops the connection. This works around a Linux kernel bug since 7.1 (commit 1c32b24c234b): IPv6 FIB lookups treat a throw route as final, while IPv4 continues to the next rule. The fix, "ipv6: Honor throw routes in fib6_lookup()", was sent to netdev on 2026-12-07 (https://lore.kernel.org/netdev/20261207203438.433842-1-mathewkastrama@gmail.com/). Once a kernel with it reaches `linuxPackages_latest`, drop the TUN subnets from `tunRanges` and keep `fake-ip-dual-stack.sh` to confirm. `fake-ip-dual-stack.sh` checks both families with an emulated exit node. This applies to locally generated and forwarded traffic. Networkd keeps an address in each family on the TUN so the kernel retains both Fake-IP routes when sing-box removes its TUN addresses during shutdown. The nftables output and forward chains drop Fake-IP traffic if the selected interface is anything other than `sbtun-router`. The input and output chains confine the split DNS address to loopback traffic. Resolved keeps the routing domains on the dummy link when sing-box stops and the TUN loses carrier. The new `/var/lib/sing-box/router-cache.db` starts with an empty Fake-IP pool and retains mappings across restarts. Flush old client DNS caches when changing pools.

The main `tailscaled` clears the remote exit-node preference and advertises NixOS as an exit node. Its DNS forwarding path uses the first resolver in `/etc/resolv.conf`, which is the local stub at `127.0.0.53`. Keep that stub first. Tailscale's normal forwarding and SNAT carry ordinary IPv4 and IPv6 traffic on the uplink.

## Local application routing

Set `services.sing-box-router.tunnels.<name>.processNames` to a list of executable basenames. Domain rules take precedence, followed by the executable's explicit policy, its inherited policy, and the direct route. A process started by a routed program inherits its mark even if the parent exits. An explicit basename in another tunnel overrides inheritance.

Each tunnel with process names gets a lane: the interface `sbproc<N>` (a sing-box TUN with the default stack, like the router TUN; the default is `mixed` in a build with gVisor: TCP through the kernel, UDP through gVisor), the mark `0x1450000 + N` and a routing table. The rule `fwmark → lane table` has priority 5100, ahead of the Fake-IP rule at 5200, so a routed process's Fake-IP traffic stays in its lane. The lane subnets use the 5200 rule too, and networkd keeps an address in each family on every lane, for the same reasons as on the router TUN (without them the lane's IPv4 route is gone after a sing-box restart). Tailnet addresses (`100.64.0.0/10`, `fd7a:115c:a1e0::/48`) are the exception: priority 5090 looks them up in Tailscale's table 52 first, which has no default route, so a routed process reaches tailnet nodes (ssh) through `tailscale0`, and the guard lets lane-marked packets leave there only for these ranges. Without it the tunnel (AWG, the exit node) would get the packet and the connection would time out. `tailnet-ssh.sh` checks the routes.

Find a name with `basename "$(readlink /proc/<pid>/exe)"`. Each name belongs to one tunnel (the build asserts it). Every name also matches `.<name>-wrapped`, because nixpkgs wrappers run the real binary under that name while the wrapper script itself runs as `bash`.

A script runs as its interpreter, so the loader also matches the exact basename of the first argument that does not start with `-`, among `argv[1]` to `argv[3]`. This covers `./x.py`, `python3 x.py` and `bash x.sh`; list `x.py` or `x.sh` as the name. Script names must be unique across the system: `cat x.sh` or `vim x.sh` is routed as well. An argument only claims a process with no tunnel or a direct one, so a process already in a tunnel keeps it when it runs a script of another tunnel; only an executable name moves it. A longer prefix such as `python3 -u -X dev x.py` is missed. The mark is inherited by children, so Firefox with all its subprocesses goes through the tunnel; use domain rules to route only some sites.

The configuration does not set browser DoH policies: Firefox and Chromium defaults apply, and a browser that resolves names over DoH bypasses the Fake-IP resolver, so its domain rules see only addresses. Set `network.trr.mode` to `5` (off) in Firefox, or turn secure DNS off in Chrome, for a routed browser.

With at least one configured process, the local resolver returns Fake-IP for public A and AAAA queries, including names outside the configured suffixes. A connection then triggers resolution on its chosen outbound. The direct outbound uses a loopback dnsmasq listener that follows the uplink nameservers in `/run/systemd/resolve/resolv.conf`. AWG and VLESS credential bootstrap use the uplink resolver independently of the Fake-IP listener. More specific link DNS routes remain available to resolved. Standalone unlisted TXT and MX queries still use direct DNS. The shared resolver receives those queries without the originating process identity.

Locally initiated TCP and UDP traffic with unknown policy is blocked. Known tunnel marks route to persistent per-tunnel interfaces, and the output guard drops a tunnel mark if it would otherwise leave on an uplink. The loader retains live process policy in kernel task storage across a service restart. A process started while the hooks were offline can retain unknown policy.

The cost of Fake-IP: HTTPS and SVCB queries (types 65 and 64) get an empty answer, so browsers get no ECH and learn HTTP/3 only from `Alt-Svc`. System DNS goes through sing-box, so name resolution stops while it is down; a routed process cannot send traffic then (its lane has no reader), and processes started by PID 1 (sshd, tailscaled) stay direct. The box check `process-down.sh` verifies both: the direct mark of a service and the drop of a routed probe. The tailnet DNS domain keeps its own route on `tailscale0` next to `~.`. The direct outbound is bound to no interface (`auto_detect_interface` would pin it to the uplink and skip Tailscale's table 52), so a host-wide exit node chosen by hand also carries name-based direct traffic; `exit-node-direct.sh` checks it.

Reboot after first enabling application routing so the desktop session and network services start with the classifier already active. The VM test module enables the same machinery with a synthetic executable. From the repository root, run `tools/box/box test --name sb-policy --system nixos --home mathew --backend vm --system-module ./tools/box/systems/nixos/process-policy-test.nix`.

The tailnet check is off by default. `tools/box/systems/nixos/tailnet-test.nix` starts a local Headscale server and the real tailscale module in the VM, and `checks/tailnet-ssh.sh` joins a second node (a network namespace behind a veth) to it. It verifies that the tailnet name resolves on `tailscale0` next to `~.` and not to a Fake-IP, and that sshd answers the other node with the router on. Add the module to the command above: `--system-module ./tools/box/systems/nixos/process-policy-test.nix --system-module ./tools/box/systems/nixos/tailnet-test.nix`. Without it the check exits at once. A connection from the host to the second node does not pass in this testbed, with or without process routing, so outbound tailnet traffic is not covered.

## Credentials and service startup

- Agenix installs the AWG profile at `/etc/sing-box/main-awg.conf` and the VLESS subscription or link at `/etc/sing-box/credits-credential`. The AWG profile is the plain wg-quick text the provider issues. Before wg-quick starts, `awg-prepare.awk` (run by the `wg-quick-awg0` unit) writes the profile it runs into the unit's runtime directory: without hooks, `DNS`, `Table` and `FwMark`, with a private table, the router's direct mark as `FwMark` (the guard drops unmarked local UDP, so the kernel transport would never reach the peer), one IPv4 `Address` and `AllowedIPs = 0.0.0.0/0`; other keys (the AmneziaWG parameters) pass through. It publishes only the tunnel address and the first IPv4 DNS server for sing-box. A profile with several peers or no IPv4 address keeps the unit from starting.
- The Nix store contains the static sing-box settings. The unprivileged pre-start renderer writes the merged JSON atomically to `/run/sing-box/config.json` with mode 0600. The service runs `sing-box check` before listening.
- The root `sing-box-vless-fetch-<name>.service` validates the candidate key in the complete rendered configuration, then atomically replaces `/etc/sing-box/credits-key` on change. It keeps the existing key on a fetch or validation failure. The first boot attempt runs after two minutes and refreshes follow every six hours. Run `sudo systemctl start sing-box-vless-fetch-credits.service` for an immediate attempt. A changed key restarts the single sing-box service and briefly interrupts active connections through all three tunnel exits.

## Apply and verify on NixOS

Run from the repository root on the host. The owner applies the system configuration. Each Home Manager switch runs as its corresponding user.

```sh
sudo nixos-rebuild switch --flake ./system-config/nixos#nixos
sudo systemctl start tailscaled-set.service
sudo systemctl restart tailscale-serve.service
sudo systemctl start sing-box-vless-fetch-credits.service
home-manager switch --flake ./home-config/mathew#mathew
home-manager switch --flake ./home-config/openclaw-npm#openclaw-npm
```

1. In the Tailscale admin console, enable the exit-node route for NixOS and grant the intended clients access to `autogroup:internet`. Select NixOS as the exit node on a client. Confirm that another tailnet device and the existing OpenClaw Serve service still open.
2. On NixOS, compare `resolvectl query gitlab.credits.com` and `resolvectl query example.com`. The first should use `sbdns-router` and return a Fake-IP. Use `ip -4 rule show` and `ip -4 route get <fake-ip>` to check the priority and link. Use `ip -4 route get 198.18.0.42 from <client-tailnet-ip> iif tailscale0` to check the forwarded case. An SSH handshake to `git@gitlab.credits.com` needs no proxy and should follow that route.
3. Compare the direct IPv4 and IPv6 public addresses from NixOS and the client with the exit selected. For a routed name check the outgoing interface or the address reported by the destination. On NixOS, packet capture can distinguish AWG data and DNS on `awg0`, the VLESS server connection on the uplink, and the embedded Tailscale transport to its peer or relay.
4. In a maintenance window, stop sing-box and verify that an already-cached Fake-IP cannot be reached and no packet to the Fake-IP or `172.19.0.5` appears on the uplink. An uncached name under a tunnel suffix must fail resolution while the service is stopped. Restart sing-box and verify recovery. Repeat the checks with each tunnel or its resolver interrupted. Check a domain from each other group and a direct destination while the selected path is unavailable. For VLESS, the remote resolver is part of the provider, so use a fixture that receives the domain to exercise resolver failure without changing the provider.

## Verify the embedded exit

The native DNS transport uses the resolver configuration of the embedded Tailscale endpoint, including the selected exit's DNS proxy when advertised. The local sing-box patch prevents native resolver sockets from falling back to the host uplink. A resolver specified by hostname needs a Tailscale-provided bootstrap address. Set `dnsServer` only when overriding native DNS, using an address reachable through the exit. Leaving `exitNode` unset blocks the tunnel route.

Set the sing-box log level temporarily to `debug` to get the authentication URL in `journalctl -u sing-box`. Authenticate the separate `nixos-sing-box` device and grant it access to the intended exit. Add the probe domain temporarily to the tunnel's normal domain list.

```nix
services.sing-box.settings.log.level = lib.mkForce "debug";
services.sing-box-router.tunnels.tailnet-exit.domainSuffixes = [ "api.ipify.org" ];
```

Use `curl --socks5-hostname 127.0.0.1:2080 https://api.ipify.org` and compare the result with the remote node's public IP. Repeat with an invalid `exitNode`, an unavailable exit, and an unavailable resolver. Those probes must fail while direct traffic still works. Check the uplink for any direct packet to the probe destination or resolver during each failure. Remove the probe and restore the usual log level. Keep the same endpoint state directory.

## Local verification

```sh
python3 -B -m unittest discover -s system-config/nixos/sing-box -p 'test_*.py'
scripts/lint.sh
nix build --no-link ./system-config/nixos#nixosConfigurations.nixos.config.system.build.toplevel
home-manager build --no-out-link --flake ./home-config/mathew#mathew
home-manager build --no-out-link --flake ./home-config/openclaw-npm#openclaw-npm
tools/box/box test --system nixos --home mathew --backend vm --system-module ./tools/box/systems/nixos/process-policy-test.nix --tests awg-route exit-node-ipv4 fake-ip-dual-stack vless-bootstrap
```

The VM exercises a local VLESS peer, a synthetic AWG interface and DNS, routing policy and Fake-IP containment in isolated namespaces. The VM checks rejection with an unavailable embedded endpoint. It lacks access to the real tailnet and providers. The container lacks the TUN device. Validate the real AWG provider, VLESS subscription, and the remote exit on the intended machines.
