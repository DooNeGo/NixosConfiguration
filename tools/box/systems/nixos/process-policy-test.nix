{ config, ... }:
{
  services.sing-box-router.tunnels.awg.processNames = [
    "router-probe"
    "router-script.py"
    "router-script.sh"
    "router-tool"
  ];
  environment.etc."sing-box/box-process-probe".text = "router-probe\n";
  # The check runs the profile preparation the real wg-quick unit would run, which the box disables.
  environment.etc."sing-box/awg-prepare.awk".text = builtins.readFile (
    builtins.head (
      builtins.match ".*(/nix/store/[^ ]*-awg-prepare.awk).*" config.systemd.services.wg-quick-awg0.preStart
    )
  );
}
