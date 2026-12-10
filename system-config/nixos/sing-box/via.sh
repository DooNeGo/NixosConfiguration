# shellcheck shell=bash
# Run a command with all its traffic going through one tunnel of the sing-box router.
fail() {
  printf 'via: %s\n' "${1//[[:cntrl:]]/}" >&2
  echo "Try 'via --help' for more information." >&2
  exit 2
}

read -ra tunnels <<<"$VIA_TUNNELS"

case "${1-}" in
-h | --help)
  cat <<USAGE
Usage: via TUNNEL COMMAND [ARGS...]
       via --list

Run COMMAND and its children through TUNNEL. A process that is already in a tunnel stays there.
Domain suffixes of a tunnel win over COMMAND: such a name goes through that tunnel.
Available tunnels: ${tunnels[*]}
USAGE
  exit 0
  ;;
--list)
  printf '%s\n' "${tunnels[@]}"
  exit 0
  ;;
--) shift ;;
-*) fail "unknown option '$1'" ;;
esac

[ "$#" -gt 0 ] || fail "missing tunnel"
tunnel=$1
shift
[ "${1-}" != -- ] || shift
[ "$#" -gt 0 ] || fail "missing command"
for known in "${tunnels[@]}"; do
  if [ "$known" = "$tunnel" ]; then
    exec "$VIA_LAUNCHERS/via-$known" "$@"
  fi
done
fail "unknown tunnel '$tunnel'; available: ${tunnels[*]}"
