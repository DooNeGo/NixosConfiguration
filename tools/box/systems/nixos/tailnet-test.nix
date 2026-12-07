# Opt-in: a Headscale server and the real tailscale module in the VM, for checks/tailnet-ssh.sh.
# Run it with --system-module ./tools/box/systems/nixos/process-policy-test.nix --system-module ./tools/box/systems/nixos/tailnet-test.nix
{ lib, pkgs, ... }:
{
  services = {
    headscale = {
      enable = true;
      address = "0.0.0.0";
      port = 8080;
      settings = {
        server_url = "http://10.77.0.1:8080";
        dns = {
          magic_dns = true;
          base_domain = "tailnet.test";
          override_local_dns = false;
          nameservers.global = [ ];
        };
        # The embedded DERP relay keeps magicsock from rebinding every few seconds; nodes find it on the veth address.
        derp = {
          urls = [ ];
          auto_update_enabled = false;
          server = {
            enabled = true;
            region_id = 999;
            region_code = "box";
            region_name = "box";
            stun_listen_addr = "0.0.0.0:3478";
            ipv4 = "10.77.0.1";
            verify_clients = false;
          };
        };
      };
    };
    # module.nix switches Tailscale off for the box; this layer turns it back on. The exit node of the real
    # configuration does not exist in a test tailnet.
    tailscale = {
      enable = lib.mkOverride 40 true;
      extraSetFlags = lib.mkForce [ ];
    };
  };
  # The second node lives in a network namespace behind the veth vts2 and talks to Headscale and to tailscaled here.
  networking.firewall.trustedInterfaces = [ "vts2" ];
  environment.systemPackages = [ pkgs.tcpdump ];
  environment.etc."sing-box/box-tailnet-test".text = "tailnet.test\n";
}
