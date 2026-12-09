{ config, ... }:
let
  awgUnit = config.systemd.services.wg-quick-awg0;
in
{
  services.sing-box-router.tunnels.awg.processNames = [
    "router-probe"
    "router-script.py"
    "router-script.sh"
    "router-tool"
  ];
  environment.etc = {
    "sing-box/box-process-probe".text = "router-probe\n";
    # The checks run the profile preparation and the policy rules the real wg-quick unit runs, which the box disables.
    "sing-box/awg-prepare.py".text = builtins.readFile (
      builtins.head (builtins.match ".*(/nix/store/[^ ]*-awg-prepare.py).*" awgUnit.preStart)
    );
    "sing-box/awg-post-start".text = awgUnit.postStart;
    "sing-box/awg-post-stop".text = awgUnit.postStop;
  };
}
