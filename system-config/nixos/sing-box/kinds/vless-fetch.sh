#!/usr/bin/env bash
# Resolve SING_BOX_VLESS_CREDENTIAL_FILE (vless:// or https://) into SING_BOX_VLESS_KEY_FILE.
# Every curl carries --noproxy '*' to avoid a loop if a proxy is configured externally.
set -euo pipefail

CRED_FILE="${SING_BOX_VLESS_CREDENTIAL_FILE:?SING_BOX_VLESS_CREDENTIAL_FILE is not set}"
KEY_FILE="${SING_BOX_VLESS_KEY_FILE:?SING_BOX_VLESS_KEY_FILE is not set}"
UA=v2rayNG/1.8.5
case "${1:-}" in
  -h|--help) echo "usage: sing-box-vless-fetch"; exit 0 ;;
esac
if (( $# != 0 )); then
  echo "sing-box-vless-fetch: unexpected arguments; see --help" >&2
  exit 2
fi

[ -r "$CRED_FILE" ] || { echo "vless-fetch: cannot read $CRED_FILE" >&2; exit 1; }
src=$(grep -m1 -v '^[[:space:]]*$' "$CRED_FILE" | tr -d '[:space:]' || true)

# Extract the first vless:// line from a subscription body (base64 if needed).
extract() {
  local body
  body=$(printf '%s\n' "$1" | base64 -d 2>/dev/null) || body=$1
  printf '%s\n' "$body" | grep -m1 -o '^vless://.*' || true
}

link=""
case "$src" in
  vless://*)
    link="$src"
    ;;
  https://*|http://*)
    # The --noproxy '*' on EVERY request is the loop guard.
    fetch() { curl -sfL --noproxy '*' -A "$UA" --max-time 30 "$@"; }
    # Without a stored key nothing else can deliver one, so retry for about ten seconds.
    retry=()
    if [ ! -s "$KEY_FILE" ]; then retry=(--retry 2 --retry-delay 5 --retry-all-errors); fi
    if ! body=$(fetch "${retry[@]}" "$src"); then
      echo "vless-fetch: first fetch failed, retrying with DoH name resolution" >&2
      body=$(fetch "${retry[@]}" --doh-url https://1.1.1.1/dns-query "$src") || exit 1
    fi
    link=$(extract "$body")
    ;;
  *)
    echo "vless-fetch: $CRED_FILE is neither vless:// nor http(s):// -- refusing" >&2
    exit 1
    ;;
esac

if [ -z "$link" ]; then
  echo "vless-fetch: no vless:// link found in $CRED_FILE response" >&2
  exit 1
fi

umask 077
check_dir=$(mktemp -d)
trap 'rm -rf -- "$check_dir"' EXIT
printf '%s\n' "$link" > "$check_dir/key"
if ! python3 -B "${SING_BOX_GENERATOR:?SING_BOX_GENERATOR is not set}" \
     --candidate "$check_dir/key" --output "$check_dir/config.json" >/dev/null 2>&1; then
  echo "vless-fetch: cannot generate the candidate VLESS configuration" >&2
  exit 1
fi

check=(sing-box -D "$check_dir" -c "$check_dir/config.json" check)
if (( EUID == 0 )); then
  chgrp sing-box "$check_dir" "$check_dir/config.json"
  chmod 0710 "$check_dir"
  chmod 0640 "$check_dir/config.json"
  check=(setpriv --reuid=sing-box --regid=sing-box --clear-groups --no-new-privs "${check[@]}")
fi
if ! "${check[@]}" >/dev/null 2>&1; then
  echo "vless-fetch: sing-box rejected the candidate VLESS configuration" >&2
  exit 1
fi

printf '%s\n' "$link" > "${KEY_FILE}.tmp"
if cmp -s "${KEY_FILE}.tmp" "$KEY_FILE"; then
  rm "${KEY_FILE}.tmp"
else
  if [ -n "${SING_BOX_VLESS_SERVICE:-}" ]; then
    # A later timer may deliver the first key after bootstrap gave up.
    if [ ! -s "$KEY_FILE" ]; then
      echo restart > "${KEY_FILE}.restart-pending"
    else
      touch "${KEY_FILE}.restart-pending"
    fi
  fi
  mv "${KEY_FILE}.tmp" "$KEY_FILE"
  echo "vless-fetch: ${KEY_FILE} updated (${#link} bytes)"
fi
if [ -e "${KEY_FILE}.restart-pending" ] && [ -n "${SING_BOX_VLESS_SERVICE:-}" ]; then
  action=try-restart
  if [ "$(cat "${KEY_FILE}.restart-pending")" = restart ]; then action=restart; fi
  systemctl "$action" --no-block "$SING_BOX_VLESS_SERVICE"
  rm "${KEY_FILE}.restart-pending"
fi
