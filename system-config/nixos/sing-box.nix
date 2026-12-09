{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.services.sing-box-router;
  process = import ./sing-box/process-policy.nix {
    inherit lib pkgs;
    inherit (cfg) tunnels;
  };
  processInterfaces = map (lane: lane.interface) process.lanes;
  allTunInterfaces = [ tun ] ++ processInterfaces;
  fakeOutputInterfaces = lib.concatMapStringsSep ", " (name: ''"${name}"'') allTunInterfaces;
  processNetworkUnits = lib.listToAttrs (
    map (
      lane:
      lib.nameValuePair "40-${lane.interface}" {
        matchConfig.Name = lane.interface;
        # Without an address of its own in each family, the kernel drops the lane's routes when sing-box removes
        # its TUN addresses on a stop, and a routed process loses IPv4 until networkd reconfigures the link.
        address = [
          "172.20.${toString lane.index}.6/32"
          "fd67:${toString lane.index}::6/128"
        ];
        networkConfig.ConfigureWithoutCarrier = true;
        linkConfig.RequiredForOnline = "no";
        routes =
          map
            (Destination: {
              inherit Destination;
              Table = lane.table;
            })
            [
              "0.0.0.0/0"
              "::/0"
            ]
          ++
            map
              (address: {
                Destination = tunSubnet address;
                Table = fakeTable;
              })
              [
                lane.address4
                lane.address6
              ];
        routingPolicyRules =
          map
            (Family: {
              inherit Family;
              FirewallMark = lane.mark;
              Table = lane.table;
              Priority = 5100;
            })
            [
              "ipv4"
              "ipv6"
            ]
          # The system stack hands each connection back to the kernel from the lane address, like the router TUN.
          ++
            map
              (address: {
                To = tunSubnet address;
                Table = fakeTable;
                Priority = 5200;
              })
              [
                lane.address4
                lane.address6
              ];
      }
    ) process.lanes
  );
  tunnelsOf = type: lib.filterAttrs (_: tunnel: tunnel.type == type) cfg.tunnels;
  # Instances of a kind are numbered in name order; the number keeps their interface names and tables apart.
  awgKinds = lib.imap0 (
    index: tag:
    import ./sing-box/kinds/awg.nix {
      inherit
        lib
        pkgs
        tag
        index
        ;
      inherit (process) directMark;
      tunnel = cfg.tunnels.${tag};
    }
  ) (lib.attrNames (tunnelsOf "amneziawg"));
  vlessKinds = map (
    tag:
    import ./sing-box/kinds/vless.nix {
      inherit
        config
        pkgs
        tag
        generatorEnv
        ;
      tunnel = cfg.tunnels.${tag};
    }
  ) (lib.attrNames (tunnelsOf "vless"));
  kinds = awgKinds ++ vlessKinds;
  kindUnits = lib.concatMap (kind: kind.units) kinds;
  exitTunnels = lib.filterAttrs (_: tunnel: tunnel.exitNode != null) (tunnelsOf "tailscale");
  instancesFile = (pkgs.formats.json { }).generate "sing-box-instances.json" (
    map (kind: kind.instance) kinds
  );
  normalizeSuffix = suffix: lib.toLower (lib.removeSuffix "." suffix);
  domainRules = lib.sort (a: b: builtins.stringLength a.suffix > builtins.stringLength b.suffix) (
    lib.concatLists (
      lib.mapAttrsToList (
        tag: tunnel:
        map (suffix: {
          inherit tag;
          suffix = normalizeSuffix suffix;
        }) tunnel.domainSuffixes
      ) cfg.tunnels
    )
  );
  domains = map (rule: rule.suffix) domainRules;
  tun = "sbtun-router";
  tunAddresses = [
    "172.19.0.1/30"
    "fd65::1/126"
  ];
  # The policy rule needs the subnets of these addresses; deriving them keeps the two in step.
  tunSubnet =
    address:
    let
      subnet = builtins.replaceStrings [ ".1/" "::1/" ] [ ".0/" "::/" ] address;
    in
    if subnet == address then
      throw "sing-box.nix: a TUN address must be host 1 of its subnet"
    else
      subnet;
  splitDnsLink = "sbdns-router";
  splitDns = "172.19.0.5";
  splitDnsPort = 5354;
  uplinkDnsPort = 5356;
  bootstrapNsswitch = pkgs.runCommand "sing-box-bootstrap-nsswitch" { } ''
    sed -E 's/^hosts:.*/hosts: files dns/' ${config.environment.etc."nsswitch.conf".source} > "$out"
  '';
  bootstrapResolver = [
    "${bootstrapNsswitch}:/etc/nsswitch.conf"
    "/run/systemd/resolve/resolv.conf:/etc/resolv.conf"
  ];
  bootstrapNetwork = lib.mkIf process.enabled {
    BindReadOnlyPaths = bootstrapResolver;
    InaccessiblePaths = [ "-/run/nscd/socket" ];
  };
  fakeRange = "198.18.0.0/15";
  fakeRange6 = "fd66::/48";
  fakeRanges = [
    fakeRange
    fakeRange6
  ];
  tunRanges = fakeRanges ++ map tunSubnet tunAddresses;
  fakeTable = 51821;
  tailnet4 = "100.64.0.0/10";
  tailnet6 = "fd7a:115c:a1e0::/48";
  tailnetRanges = [
    tailnet4
    tailnet6
  ];
  octet = "(25[0-5]|2[0-4][0-9]|1[0-9][0-9]|[1-9]?[0-9])";
  ipv4 = "(${octet}\\.){3}${octet}";
  ipAddress = lib.types.addCheck lib.types.str (
    address:
    builtins.match ipv4 address != null
    || (
      lib.hasInfix ":" address
      && !lib.hasInfix "/" address
      && (builtins.tryEval (lib.network.ipv6.fromString address).address).success
    )
  );
  useNativeTailscaleDns = lib.any (tunnel: tunnel.dnsServer == null) (lib.attrValues exitTunnels);
  outbound = tag: {
    type = "block";
    inherit tag;
  };
  # The exit resolves its own names, so the endpoint's resolver goes in front of the route.
  routeVia =
    match: tag:
    lib.optional (exitTunnels ? ${tag}) (
      match
      // {
        action = "resolve";
        server = "dns-${tag}";
      }
    )
    ++ [
      (
        match
        // {
          action = "route";
          outbound = tag;
        }
      )
    ];
  # TXT, MX and SRV carry data a Fake-IP cannot stand for, so a name of a tunnel asks that tunnel's DNS. A tunnel without
  # a DNS server of its own (VLESS resolves on its server) answers them empty; the generator does the same for an AWG
  # tunnel that has no profile yet.
  hasTunnelDns = tag: cfg.tunnels.${tag}.type == "amneziawg" || exitTunnels ? ${tag};
  tunnelDataRules = map (
    { tag, suffix }:
    {
      inbound = [ "split-dns" ];
      domain_suffix = [ suffix ];
      query_type = [
        "TXT"
        "MX"
        "SRV"
      ];
    }
    // (
      if hasTunnelDns tag then
        {
          action = "route";
          server = "dns-${tag}";
        }
      else
        {
          action = "predefined";
          rcode = "NOERROR";
        }
    )
  ) domainRules;
  generator = pkgs.runCommand "sing-box-generator" { } ''
    install -D ${./sing-box/generate-config.py} "$out/generate-config.py"
    install -D ${./sing-box/kinds/awg.py} "$out/kinds/awg.py"
    install -D ${./sing-box/kinds/vless.py} "$out/kinds/vless.py"
  '';
  settingsFile =
    (pkgs.formats.json { }).generate "sing-box-static.json"
      config.services.sing-box.settings;
  generatorEnv = {
    SING_BOX_STATIC_CONFIG = "${settingsFile}";
    SING_BOX_INSTANCES = "${instancesFile}";
    SING_BOX_GENERATOR = "${generator}/generate-config.py";
  };
  waitLink = pkgs.writeShellApplication {
    name = "sing-box-wait-link";
    text = builtins.readFile ./sing-box/wait-link.sh;
    runtimeInputs = [ pkgs.coreutils ];
  };
  singBox = lib.getExe config.services.sing-box.package;
in
{
  options.services.sing-box-router.tunnels = lib.mkOption {
    description = "Named tunnel configurations and their domain suffixes.";
    type = lib.types.attrsOf (
      lib.types.submodule (
        { name, ... }: {
          options = {
            type = lib.mkOption {
              type = lib.types.enum [
                "amneziawg"
                "vless"
                "tailscale"
              ];
              description = "Transport used by the tunnel.";
            };
            domainSuffixes = lib.mkOption {
              type = lib.types.listOf (lib.types.strMatching "[a-zA-Z0-9_-]+(\\.[a-zA-Z0-9_-]+)*\\.?");
              default = [ ];
              description = "DNS suffixes routed through the tunnel.";
            };
            processNames = lib.mkOption {
              type = lib.types.listOf (lib.types.strMatching "[^/]+");
              default = [ ];
              description = "Exact executable basenames routed through this tunnel.";
            };
            configFile = lib.mkOption {
              type = lib.types.nullOr (lib.types.strMatching "/.+");
              default = null;
              description = "Runtime path to the AmneziaWG or VLESS configuration.";
            };
            credentialSource = lib.mkOption {
              type = lib.types.nullOr lib.types.path;
              default = null;
              description = "Store path of the encrypted configuration; a change restarts the AmneziaWG units.";
            };
            hostname = lib.mkOption {
              type = lib.types.nonEmptyStr;
              default = "nixos-sing-box-${name}";
              description = "Name of the embedded Tailscale node.";
            };
            stateDirectory = lib.mkOption {
              type = lib.types.nonEmptyStr;
              default = "tailscale-${name}";
              description = "State directory of the embedded Tailscale node, below the sing-box state directory.";
            };
            exitNode = lib.mkOption {
              type = lib.types.nullOr lib.types.nonEmptyStr;
              default = null;
              description = "Remote Tailscale exit node hostname or address.";
            };
            dnsServer = lib.mkOption {
              type = lib.types.nullOr ipAddress;
              default = null;
              description = "Override the tunnel's native DNS with this resolver IP.";
            };
          };
        }
      )
    );
  };

  config = {
    assertions = [
      {
        assertion = process.uniqueNames;
        message = "sing-box-router processNames must be unique.";
      }
      {
        assertion = cfg.tunnels != { };
        message = "sing-box-router needs at least one tunnel.";
      }
      {
        assertion = lib.all (tunnel: tunnel.type == "tailscale" || tunnel.configFile != null) (
          lib.attrValues cfg.tunnels
        );
        message = "sing-box-router requires configFile for AmneziaWG and VLESS tunnels.";
      }
      {
        assertion = lib.all (tag: builtins.match "[a-z][a-z0-9-]*" tag != null) (lib.attrNames cfg.tunnels);
        message = "sing-box-router tunnel names must be lowercase letters, digits and dashes.";
      }
      {
        assertion = domains == lib.unique domains;
        message = "sing-box-router domainSuffixes must be unique after normalization.";
      }
    ];

    services = {
      resolved.enable = true;
      dnsmasq = lib.mkIf process.enabled {
        enable = true;
        resolveLocalQueries = false;
        settings = {
          listen-address = "127.0.0.1";
          bind-interfaces = true;
          port = uplinkDnsPort;
          resolv-file = "/run/systemd/resolve/resolv.conf";
        };
      };
      sing-box = {
        enable = true;
        package = lib.mkIf useNativeTailscaleDns (
          pkgs.sing-box.overrideAttrs (old: {
            patches = (old.patches or [ ]) ++ [ ./sing-box/tailscale-exit-dns.patch ];
          })
        );
        settings = {
          log = {
            level = "warn";
            timestamp = true;
          };
          inbounds = [
            {
              type = "mixed";
              tag = "mixed-in";
              listen = "127.0.0.1";
              listen_port = 2080;
            }
            {
              type = "tun";
              tag = "tun-in";
              interface_name = tun;
              address = tunAddresses;
              auto_route = false;
            }
            {
              type = "direct";
              tag = "split-dns";
              listen = splitDns;
              listen_port = splitDnsPort;
            }
          ]
          ++ map (lane: {
            type = "tun";
            tag = "process-${lane.tag}";
            interface_name = lane.interface;
            address = [
              lane.address4
              lane.address6
            ];
            auto_route = false;
          }) process.lanes;
          outbounds = [
            {
              type = "direct";
              tag = "direct";
            }
          ]
          ++ lib.mapAttrsToList (tag: _: outbound tag) (
            lib.filterAttrs (tag: _: !(exitTunnels ? ${tag})) cfg.tunnels
          );
          endpoints = lib.mapAttrsToList (tag: tunnel: {
            type = "tailscale";
            inherit tag;
            inherit (tunnel) hostname;
            state_directory = tunnel.stateDirectory;
            exit_node = tunnel.exitNode;
          }) exitTunnels;
          dns = {
            servers = [
              {
                type = "udp";
                tag = "dns-local";
                server = "127.0.0.53";
                bind_interface = "lo";
              }
              {
                type = "fakeip";
                tag = "dns-fakeip";
                inet4_range = fakeRange;
                inet6_range = fakeRange6;
              }
            ]
            ++ lib.optional process.enabled {
              type = "udp";
              tag = "dns-direct";
              server = "127.0.0.1";
              server_port = uplinkDnsPort;
              bind_interface = "lo";
            }
            ++ lib.mapAttrsToList (
              tag: tunnel:
              {
                tag = "dns-${tag}";
              }
              // (
                if tunnel.dnsServer == null then
                  {
                    type = "tailscale";
                    endpoint = tag;
                    accept_default_resolvers = true;
                  }
                else
                  {
                    type = "udp";
                    server = tunnel.dnsServer;
                    detour = tag;
                  }
              )
            ) exitTunnels;
            final = "dns-local";
            rules = [
              (
                {
                  inbound = [ "split-dns" ];
                  query_type = [
                    "A"
                    "AAAA"
                  ];
                  action = "route";
                  server = "dns-fakeip";
                }
                // lib.optionalAttrs (!process.enabled) { domain_suffix = domains; }
              )
            ]
            ++ tunnelDataRules
            ++ [
              {
                inbound = [ "split-dns" ];
                domain_suffix = domains;
                action = "predefined";
                rcode = "NOERROR";
              }
            ]
            ++ lib.optionals process.enabled [
              {
                inbound = [ "split-dns" ];
                # Real address hints would bypass Fake-IP during connection setup.
                query_type = [
                  "HTTPS"
                  "SVCB"
                ];
                action = "predefined";
                rcode = "NOERROR";
              }
              {
                inbound = [ "split-dns" ];
                action = "route";
                server = "dns-direct";
              }
            ]
            ++ [
              # The split DNS listener must never recurse via resolved.
              {
                inbound = [ "split-dns" ];
                action = "predefined";
                rcode = "REFUSED";
              }
            ];
          };
          route = {
            default_domain_resolver = if process.enabled then "dns-direct" else "dns-local";
            final = "direct";
            rules =
              lib.optional (exitTunnels != { }) {
                inbound = lib.attrNames exitTunnels;
                action = "reject";
              }
              ++ [
                {
                  inbound = [ "split-dns" ];
                  action = "hijack-dns";
                }
              ]
              ++ lib.concatMap ({ tag, suffix }: routeVia { domain_suffix = [ suffix ]; } tag) domainRules
              ++ lib.concatMap (lane: routeVia { inbound = [ "process-${lane.tag}" ]; } lane.tag) process.lanes
              ++ (
                if process.enabled then
                  [
                    # An ICMP flow to a Fake-IP name needs its addresses before it can leave directly.
                    {
                      inbound = [ "tun-in" ];
                      network = [ "icmp" ];
                      action = "resolve";
                      server = "dns-direct";
                    }
                    {
                      inbound = [ "tun-in" ];
                      action = "route";
                      outbound = "direct";
                    }
                  ]
                else
                  [
                    {
                      inbound = [ "tun-in" ];
                      action = "reject";
                    }
                  ]
              );
          };
          experimental.cache_file = {
            enabled = true;
            path = "router-cache.db";
            store_fakeip = true;
          };
        };
      };
      failure-notify.units = [ "sing-box" ] ++ lib.concatMap (kind: kind.failureUnits) kinds;
    };

    systemd = {
      network = {
        netdevs = {
          "40-${tun}" = {
            netdevConfig = {
              Kind = "tun";
              Name = tun;
            };
            tunConfig = {
              User = "sing-box";
              Group = "sing-box";
            };
          };
          "40-${splitDnsLink}".netdevConfig = {
            Kind = "dummy";
            Name = splitDnsLink;
          };
        }
        // lib.listToAttrs (
          map (
            lane:
            lib.nameValuePair "40-${lane.interface}" {
              netdevConfig = {
                Kind = "tun";
                Name = lane.interface;
              };
              tunConfig = {
                User = "sing-box";
                Group = "sing-box";
              };
            }
          ) process.lanes
        );
        networks = {
          "40-${tun}" = {
            matchConfig.Name = tun;
            # Keep addresses in both families so routes survive sing-box shutdown.
            address = [
              "172.19.0.6/32"
              "fd65::6/128"
            ];
            networkConfig.ConfigureWithoutCarrier = true;
            linkConfig.RequiredForOnline = "no";
            routes = map (range: {
              Destination = range;
              Table = fakeTable;
            }) tunRanges;
            # These rules have to precede Tailscale's 5210–5270 rules. The TUN subnets are among them because the system
            # stack hands each connection back to the kernel from them, and the IPv6 reverse path check does not follow
            # the throw routes Tailscale puts there.
            routingPolicyRules =
              map (range: {
                To = range;
                Table = fakeTable;
                Priority = 5200;
              }) tunRanges
              ++ lib.optionals (process.enabled && config.services.tailscale.enable) (
                map (range: {
                  To = range;
                  # Table 52 is Tailscale's own; it holds no default route, so other destinations fall through.
                  Table = 52;
                  Priority = 5090;
                }) tailnetRanges
              );
          };
          # Resolved drops a link's DNS scope when sing-box stops and its TUN loses carrier.
          "40-${splitDnsLink}" = {
            matchConfig.Name = splitDnsLink;
            address = [ "${splitDns}/32" ];
            dns = [ "${splitDns}:${toString splitDnsPort}" ];
            domains = map (domain: "~${domain}") domains ++ lib.optional process.enabled "~.";
            networkConfig.DNSDefaultRoute = false;
            linkConfig.RequiredForOnline = "no";
          };
        }
        // processNetworkUnits;
      };

      timers = lib.mergeAttrsList (map (kind: kind.timers or { }) kinds);
      services = lib.mkMerge [
        (lib.mergeAttrsList (map (kind: kind.services) kinds))
        (lib.genAttrs kindUnits (_: {
          serviceConfig = bootstrapNetwork;
        }))
        {
          sing-box-process-policy = lib.mkIf process.enabled process.service;
          sing-box = {
            after = [
              "systemd-networkd.service"
              "systemd-resolved.service"
            ]
            ++ map (unit: "${unit}.service") (lib.concatMap (kind: kind.units) awgKinds)
            ++ lib.optionals process.enabled [
              "dnsmasq.service"
              "sing-box-process-policy.service"
            ];
            wants = [
              "systemd-networkd.service"
              "systemd-resolved.service"
            ]
            ++ map (unit: "${unit}.service") (lib.concatMap (kind: kind.units) awgKinds)
            ++ lib.optionals process.enabled [
              "dnsmasq.service"
              "sing-box-process-policy.service"
            ];
            restartTriggers = lib.concatMap (kind: kind.restartTriggers) awgKinds;
            environment = generatorEnv;
            serviceConfig = {
              ExecStartPre = lib.mkForce (
                map (name: "${lib.getExe waitLink} ${name}") allTunInterfaces
                ++ [
                  "${config.systemd.package}/lib/systemd/systemd-networkd-wait-online --interface=${splitDnsLink}:routable --ipv4 --timeout=30"
                  "${pkgs.python3}/bin/python3 -B ${generator}/generate-config.py"
                  "${singBox} -D /var/lib/sing-box -c /run/sing-box/config.json check"
                ]
              );
              LoadCredential = map (kind: "${kind.instance.credential}:${kind.keyFile}") vlessKinds;
              # systemd rejects an empty fallback, and the renderer strips the newline.
              SetCredential = map (kind: "${kind.instance.credential}:\\n") vlessKinds;
              AmbientCapabilities = [
                "CAP_NET_ADMIN"
                "CAP_NET_RAW"
              ];
              CapabilityBoundingSet = [
                "CAP_NET_ADMIN"
                "CAP_NET_RAW"
              ];
              NoNewPrivileges = true;
              ProtectSystem = "strict";
              ProtectHome = true;
              PrivateTmp = true;
              ProtectKernelTunables = true;
              ProtectControlGroups = true;
            };
          };
        }
      ];
    };

    networking = {
      wg-quick.interfaces = lib.mergeAttrsList (map (kind: kind.wgInterfaces) awgKinds);
      firewall.trustedInterfaces = allTunInterfaces;
      nftables.tables.sing-box-guard = {
        family = "inet";
        content = ''
          chain input {
            type filter hook input priority filter; policy accept;
            ip daddr ${splitDns} iifname != "lo" drop
          }
          chain output {
            type filter hook output priority filter; policy accept;
            ip daddr ${fakeRange} oifname != { ${fakeOutputInterfaces} } drop
            ip6 daddr ${fakeRange6} oifname != { ${fakeOutputInterfaces} } drop
            ${lib.optionalString process.enabled ''
              ${lib.optionalString config.services.tailscale.enable ''
                oifname "${config.services.tailscale.interfaceName}" ip daddr 100.100.100.100 meta mark 0 meta l4proto { tcp, udp } th dport 53 return
                oifname "${config.services.tailscale.interfaceName}" ip6 daddr fd7a:115c:a1e0::53 meta mark 0 meta l4proto { tcp, udp } th dport 53 return
              ''}
              # TCP SYN-ACK packets can carry no socket mark.
              oifname != "lo" meta l4proto { tcp, udp } meta mark 0 ct direction original drop
              oifname != "lo" meta l4proto { tcp, udp } meta mark 0 ct state { invalid, untracked } drop
              meta mark & 0xffff0000 == ${toString process.directMark} meta mark != { ${
                lib.concatMapStringsSep ", " toString (
                  [ process.directMark ] ++ map (lane: lane.mark) process.lanes
                )
              } } oifname != "lo" drop
              ${lib.optionalString config.services.tailscale.enable ''
                oifname "${config.services.tailscale.interfaceName}" ip daddr ${tailnet4} return
                oifname "${config.services.tailscale.interfaceName}" ip6 daddr ${tailnet6} return
              ''}
              ${lib.concatMapStringsSep "\n" (lane: ''
                meta mark ${toString lane.mark} oifname != { "lo", "${lane.interface}" } drop
              '') process.lanes}
            ''}
            ip daddr ${splitDns} oifname != "lo" drop
          }
          chain forward {
            type filter hook forward priority filter; policy accept;
            ip daddr ${fakeRange} oifname != "${tun}" drop
            ip6 daddr ${fakeRange6} oifname != "${tun}" drop
          }
        '';
      };
    };
  };
}
