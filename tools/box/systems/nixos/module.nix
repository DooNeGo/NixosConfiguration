{ lib, pkgs, ... }:
let
  # Not tested yet, and they need what the box lacks (a btrfs mount, a disk, the network, secrets). Each comes back
  # with the environment it needs when a change asks for it.
  disabledUnits = [
    "btrbk-home"
    "btrbk-system"
    "wg-quick-awg0"
  ];
in
{
  # What lib.sh and the checks of this layer use.
  environment.systemPackages = with pkgs; [
    grim
    imagemagick
    jq
  ];

  # The sysfs entries of the real machine name its devices.
  boot.kernel.sysfs = lib.mkForce { };

  # Not tested; the document portal also needs a FUSE mount that a rootless container cannot make.
  xdg.portal.enable = lib.mkForce false;

  services = {
    btrbk.instances = lib.mkForce { };
    murmur.enable = lib.mkForce false;
    smartd.enable = lib.mkForce false;
    tailscale = {
      enable = lib.mkForce false;
      serve.enable = lib.mkForce false;
    };
    # Not tested, and in a container cupsd spins after SIGTERM (its notifier is owned by nobody) and holds up the stop.
    printing.enable = lib.mkForce false;
  };

  environment.etc."sing-box/box-credential".text =
    "vless://00000000-0000-4000-8000-000000000001@127.0.0.1:29920?type=ws&path=%2Fbox&security=none\n";
  systemd.services =
    lib.genAttrs disabledUnits (_: {
      enable = lib.mkForce false;
    })
    // {
      sing-box-vless-fetch-credits.environment.SING_BOX_VLESS_CREDENTIAL_FILE = lib.mkForce "/etc/sing-box/box-credential";
    };
}
