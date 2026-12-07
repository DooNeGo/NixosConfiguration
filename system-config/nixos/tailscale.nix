{ config, ... }:
{
  services.tailscale = {
    enable = true;
    useRoutingFeatures = "server";
    extraSetFlags = [
      "--exit-node="
      "--exit-node-allow-lan-access=true"
      "--advertise-exit-node=false"
    ];
    serve = {
      enable = true;
      services = {
        openclaw-webui.endpoints = {
          "tcp:80" = "http://127.0.0.1:19001";
          "tcp:443" = "https://127.0.0.1:19001";
        };
      };
    };
  };

  networking.firewall = {
    trustedInterfaces = [ config.services.tailscale.interfaceName ];
    allowedUDPPorts = [ config.services.tailscale.port ];
  };

  systemd.services = {
    tailscaled.serviceConfig.Environment = [
      "TS_DEBUG_FIREWALL_MODE=nftables"
    ];

    # tailscaled counts as started before it has joined the tailnet, and `serve set-config` then fails with NoState.
    tailscale-serve.serviceConfig = {
      Restart = "on-failure";
      RestartSec = "10s";
    };
  };
}
