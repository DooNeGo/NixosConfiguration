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

  # The sing-box user cannot read the 0600 profile, so the unit publishes the tunnel address and the DNS server next to it.
  runDir = "/run/sing-box-awg-${interface}";
  addrFile = "${runDir}/address";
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
      gawk
    ];
    serviceConfig = {
      RuntimeDirectory = "sing-box-awg-${interface}";
      RuntimeDirectoryMode = "0755";
      RuntimeDirectoryPreserve = "yes";
    };
    # The profile comes from the provider and runs as root, so awg-prepare.awk drops its hooks, DNS and table.
    preStart = ''
      (umask 077; awk -v table=${table} -v mark=${toString directMark} -v addr=${addrFile} -v dns=${dnsFile} \
        -f ${./awg-prepare.awk} ${tunnel.configFile} > ${confFile}.tmp)
      mv ${confFile}.tmp ${confFile}
      chmod 0644 ${addrFile} ${dnsFile}
    '';
    postStart = ''
      addr=$(cat ${addrFile})
      ${ip} -4 rule del from "$addr" lookup ${table} priority ${rulePriority} 2>/dev/null || true
      ${ip} -4 rule add from "$addr" lookup ${table} priority ${rulePriority}
    '';
    postStop = ''
      if [ -r ${addrFile} ]; then
        ${ip} -4 rule del from "$(cat ${addrFile})" lookup ${table} priority ${rulePriority} 2>/dev/null || true
      fi
    '';
  };
}
