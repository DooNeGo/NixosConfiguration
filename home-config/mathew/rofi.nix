{
  config,
  lib,
  pkgs,
  ...
}:
let
  style = import ./style lib;
  theme = pkgs.writeText "rofi-glass.rasi" (style.subst (builtins.readFile ./rofi-glass.rasi));
  clipboardPick = pkgs.writeShellApplication {
    name = "clipboard-pick";
    runtimeInputs = with pkgs; [
      cliphist
      imagemagick
      jq
      rofi
      wl-clipboard
      wtype
    ];
    text = builtins.readFile ./clipboard-pick.sh;
  };
  viaPick = pkgs.writeShellApplication {
    name = "via-pick";
    runtimeInputs = with pkgs; [
      libnotify
      rofi
    ];
    text = builtins.readFile ./via-pick.sh;
  };
in
{
  home.packages = [
    clipboardPick
    viaPick
  ];

  # The launcher (SUPER+E), the launcher in a chosen tunnel (SUPER+SHIFT+E) and the clipboard history (SUPER+V). The colours come from the wallpaper palette.
  programs.rofi = {
    enable = true;
    theme = "${theme}";
    settings = {
      terminal = "kitty";
      show-icons = true;
      icon-theme = config.gtk.iconTheme.name;
      display-drun = "󰀻";
      drun-display-format = "{name}";
    };
  };
}
