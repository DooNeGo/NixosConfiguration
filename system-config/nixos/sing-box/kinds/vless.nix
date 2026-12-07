{
  config,
  pkgs,
  tag,
  tunnel,
  generatorEnv,
}:
let
  unit = "sing-box-vless-fetch-${tag}";
  keyFile = "/etc/sing-box/${tag}-key";
  vlessFetch = pkgs.writeShellApplication {
    name = "sing-box-vless-fetch";
    text = builtins.readFile ./vless-fetch.sh;
    runtimeInputs = with pkgs; [
      curl
      coreutils
      diffutils
      gnused
      gnugrep
      python3
      config.services.sing-box.package
      systemd
      util-linux
    ];
  };
in
{
  inherit keyFile;
  units = [ unit ];
  failureUnits = [ unit ];
  instance = {
    type = "vless";
    inherit tag;
    credential = "${tag}-key";
  };

  services.${unit} = {
    description = "Fetch and validate the sing-box VLESS credential of ${tag}";
    wants = [ "network-online.target" ];
    after = [ "network-online.target" ];
    environment = generatorEnv // {
      SING_BOX_VLESS_TAG = tag;
      SING_BOX_VLESS_CREDENTIAL_FILE = tunnel.configFile;
      SING_BOX_VLESS_KEY_FILE = keyFile;
      SING_BOX_VLESS_SERVICE = "sing-box.service";
    };
    serviceConfig = {
      Type = "oneshot";
      ExecStart = "${vlessFetch}/bin/sing-box-vless-fetch";
      NoNewPrivileges = true;
      PrivateTmp = true;
      ProtectHome = true;
      ProtectSystem = "strict";
      ReadWritePaths = [ "/etc/sing-box" ];
    };
  };

  timers.${unit} = {
    wantedBy = [ "timers.target" ];
    timerConfig = {
      OnBootSec = "2min";
      OnUnitActiveSec = "6h";
    };
  };
}
