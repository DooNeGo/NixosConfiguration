{
  lib,
  pkgs,
  tag,
  tunnel,
  index,
  directMark,
}:

let
  interface = "awg${toString index}";
  # Clear of the Fake-IP table 51821 and the process lanes from 51830.
  table = toString (51900 + index);
  ip = "${pkgs.iproute2}/bin/ip";

  # The source-specific lookup precedes Tailscale's policy rules.
  rulePriority = "5000";

  wgUnit = "wg-quick-${interface}";

  # A family the profile lacks has an empty address file and no rule; a stale rule is removed before a new one is added.
  rules =
    action:
    lib.concatMapStringsSep "\n"
      (family: ''
        addr=$(cat ${if family == "-4" then addrFile else addr6File} 2>/dev/null || true)
        if [ -n "$addr" ]; then
          ${ip} ${family} rule del from "$addr" lookup ${table} priority ${rulePriority} 2>/dev/null || true
          ${lib.optionalString (
            action == "add"
          ) ''${ip} ${family} rule add from "$addr" lookup ${table} priority ${rulePriority}''}
        fi
      '')
      [
        "-4"
        "-6"
      ];

  # The sing-box user cannot read the 0600 profile, so the unit publishes the tunnel addresses and the DNS server next to it.
  runDir = "/run/sing-box-awg-${interface}";
  addrFile = "${runDir}/address";
  addr6File = "${runDir}/address6";
  dnsFile = "${runDir}/dns";
  confFile = "${runDir}/${interface}.conf";

  # A new encrypted profile restarts the tunnel and sing-box, which reads its address.
  restartTriggers = lib.optional (tunnel.credentialSource != null) tunnel.credentialSource;
in
{
  units = [ wgUnit ];
  inherit restartTriggers;
  failureUnits = [ wgUnit ];

  instance = {
    type = "amneziawg";
    inherit tag interface;
    address_file = addrFile;
    address6_file = addr6File;
    dns_file = dnsFile;
    dns_server = if tunnel.dnsServer == null then "" else tunnel.dnsServer;
  };

  wgInterfaces.${interface} = {
    type = "amneziawg";
    configFile = confFile;
  };

  services.${wgUnit} = {
    inherit restartTriggers;
    path = with pkgs; [
      coreutils
      python3
    ];
    serviceConfig = {
      RuntimeDirectory = "sing-box-awg-${interface}";
      RuntimeDirectoryMode = "0755";
      RuntimeDirectoryPreserve = "yes";
    };
    # The profile comes from the provider and runs as root, so awg-prepare.py drops its hooks, DNS and table.
    preStart = ''
      (umask 077; python3 -B ${./awg-prepare.py} ${tunnel.configFile} --table ${table} --mark ${toString directMark} \
        --address4 ${addrFile} --address6 ${addr6File} --dns ${dnsFile} > ${confFile}.tmp)
      mv ${confFile}.tmp ${confFile}
      chmod 0644 ${addrFile} ${addr6File} ${dnsFile}
    '';
    postStart = ''
      ${rules "add"}
    '';
    postStop = ''
      ${rules "del"}
    '';
  };
}
