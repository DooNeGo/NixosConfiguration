{
  pkgs,
  inputs,
  ...
}:
let
  patchAudacious =
    package:
    package.overrideAttrs (old: {
      postPatch = (old.postPatch or "") + ''
        substituteInPlace src/libaudqt/audqt.cc \
          --replace-fail 'qapp->setApplicationName("Audacious");' \
            'qapp->setDesktopFileName("audacious"); qapp->setApplicationName("Audacious");'
      '';
    });
  audaciousBare = patchAudacious pkgs.audacious-bare;
in
{
  imports = [
    inputs.nix-flatpak.homeManagerModules.nix-flatpak
    ./hyprland.nix
    ./theme.nix
    ./gtk.nix
    ./qt.nix
    ./env.nix
    ./mako.nix
    ./mangohud.nix
    ./kitty.nix
    ./waybar.nix
    ./hyprlock.nix
    ./hypridle.nix
    ./wlsunset.nix
    ./fastfetch.nix
    ./wallpaper
    ./hyprpaper.nix
    ./hyprlock-initial.nix
    ../shared/zsh.nix
    ./zsh-theme.nix
    ../shared/auto-expire.nix
    ../shared/git.nix
    ../shared/git-identity.nix
    ../shared/maui-dev.nix
    ../shared/ssh.nix
    ./rofi.nix
    ./nemo.nix
    ./yazi.nix
    ./xdg.nix
    ./obs-studio.nix
    ./podman.nix
  ];

  home = {
    username = "mathew";
    homeDirectory = "/home/mathew";
    stateVersion = "26.11";
    packages = with pkgs; [
      telegram-desktop
      freerdp
      obsidian
      compsize
      osu-lazer-bin
      hyprpicker
      wl-clipboard
      hyprpwcenter
      discord
      spotify
      google-chrome
      kdePackages.gwenview
      gpu-screen-recorder-gtk
      polychromatic
      mumble
      teams-for-linux
      libreoffice
      crosspipe
      pwvucontrol
      (patchAudacious (
        audacious-bare.override {
          withPlugins = true;
          audacious-plugins = audacious-plugins.override { audacious-bare = audaciousBare; };
        }
      ))
      smartmontools
      flatpak
      qbittorrent
      postman
      protonup-qt
    ];
  };

  services = {
    remmina = {
      enable = true;
      systemdService.enable = false;
    };

    flatpak.packages = [
      "ru.linux_gaming.PortProton"
    ];

    hyprpolkitagent.enable = true;
    cliphist.enable = true;
  };

  programs = {
    vscode = {
      enable = false;
      package = pkgs.vscode-fhs;
    };

    hyprshot = {
      enable = true;
      saveLocation = "$HOME/Pictures/Screenshots";
    };

    firefox = {
      enable = true;
      profiles = {
        default = { };
      };
    };

    btop = {
      enable = true;
    };
  };
}
