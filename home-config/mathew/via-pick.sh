# shellcheck shell=bash
# Pick a sing-box tunnel, then open the launcher inside it: every app the launcher starts goes through that tunnel.
command -v via >/dev/null || {
  notify-send "via-pick" "the via command is missing (the NixOS system config provides it)"
  exit 1
}
tunnel=$(via --list | rofi -dmenu -no-custom -p "󰖂") || exit 0
exec via -- "$tunnel" rofi -show drun
