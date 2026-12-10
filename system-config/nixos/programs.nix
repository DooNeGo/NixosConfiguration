{ pkgs, ... }:
{
  environment.systemPackages = with pkgs; [
    htop
    kdiskmark
    nixfmt
    nixfmt-tree
    deadnix
    statix
    shellcheck
    ruff
    jq
    sshpass
    home-manager
    agenix
    iotop
    iftop
    unzip
    zip
    pv
    ntfs3g
  ];

  programs = {
    zsh.enable = true;
    gpu-screen-recorder.enable = true;
    wireshark.enable = true;
  };

  services.gnome.gnome-keyring.enable = true;
}
