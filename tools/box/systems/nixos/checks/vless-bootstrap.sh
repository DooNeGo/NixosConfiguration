# shellcheck shell=bash
# backends: vm
key=/etc/sing-box/credits-key
credential=/etc/sing-box/box-credential
fetch=sing-box-vless-fetch-credits.service
timer=sing-box-vless-fetch-credits.timer
tunnel=sing-box.service
tmp=$(mktemp -d)
cleanup() {
  if [ -e "$credential.saved" ]; then mv -Tf "$credential.saved" "$credential"; fi
  if [ -n "${server_pid:-}" ]; then kill "$server_pid" 2>/dev/null || true; fi
  if [ -n "${http_pid:-}" ]; then kill "$http_pid" 2>/dev/null || true; fi
  if [ -n "${dns_pid:-}" ]; then kill "$dns_pid" 2>/dev/null || true; fi
  rm -rf -- "$tmp"
  systemctl start "$timer"
}
trap cleanup EXIT
systemctl stop "$timer" "$fetch" "$tunnel"
systemctl reset-failed "$tunnel"
rm -f -- "$key"
systemctl start "$tunnel"
systemctl is-active --quiet "$tunnel"
test "$(stat -c %a /run/sing-box/config.json)" = 600
jq -e '.outbounds[] | select(.tag == "credits" and .type == "block")' /run/sing-box/config.json >/dev/null
jq -e '.dns.servers[] | select(.tag == "dns-tailnet-exit" and .type == "tailscale"
  and .endpoint == "tailnet-exit" and .accept_default_resolvers)' /run/sing-box/config.json >/dev/null
# Direct ICMP to a Fake-IP name needs a resolve before the route to direct.
jq -e '.route.rules | (map(.action == "resolve" and .network == ["icmp"] and .inbound == ["tun-in"]) | index(true)) as $resolve
  | (map(.action == "route" and .outbound == "direct" and .inbound == ["tun-in"]) | index(true)) as $direct
  | $resolve != null and $direct != null and $resolve < $direct' /run/sing-box/config.json >/dev/null

cat > "$tmp/server.json" <<'JSON'
{
  "inbounds": [{
    "type": "vless", "listen": "127.0.0.1", "listen_port": 29920,
    "transport": {"type": "ws", "path": "/box"},
    "users": [{"uuid": "00000000-0000-4000-8000-000000000001"}]
  }],
  "dns": {"servers": [{"type": "udp", "tag": "fixture-dns", "server": "127.0.0.1", "server_port": 29923}]},
  "outbounds": [{"type": "direct", "tag": "origin"}],
  "route": {"default_domain_resolver": "fixture-dns", "rules": [
    {"domain": "gitlab.credits.com", "action": "resolve", "server": "fixture-dns", "strategy": "ipv4_only", "disable_cache": true},
    {"domain": "gitlab.credits.com", "action": "route", "outbound": "origin", "override_port": 29921},
    {"action": "reject"}
  ]}
}
JSON
printf '%s\n' box-origin > "$tmp/origin"
python3 -m http.server 29921 --bind 127.0.0.1 --directory "$tmp" &
http_pid=$!
dnsmasq --no-daemon --no-resolv --no-hosts --bind-interfaces \
  --listen-address=127.0.0.1 --port=29923 --address=/gitlab.credits.com/127.0.0.1 &
dns_pid=$!
sing-box -D "$tmp" -c "$tmp/server.json" run &
server_pid=$!

proxy() { curl --fail --silent --show-error --max-time 4 --noproxy "" -x http://127.0.0.1:2080 "$1"; }
for _ in {1..30}; do
  if body=$(proxy http://127.0.0.1:29921/origin) && [ "$body" = box-origin ]; then break; fi
  sleep 0.2
done
test "$(proxy http://127.0.0.1:29921/origin)" = box-origin
if proxy http://gitlab.credits.com/origin || proxy http://discord.com/origin; then exit 1; fi

systemctl start "$fetch"
cmp "$credential" "$key"
for _ in {1..30}; do
  if systemctl is-active --quiet "$tunnel" && test -r /run/sing-box/config.json \
      && jq -e '.outbounds[] | select(.tag == "credits" and .type == "vless")' /run/sing-box/config.json >/dev/null; then
    break
  fi
  sleep 0.2
done
test "$(proxy http://gitlab.credits.com/origin)" = box-origin
fake=$(getent ahostsv4 gitlab.credits.com | awk 'NR == 1 { print $1 }')
ip -4 route get "$fake" | grep -qw sbtun-router
test "$(curl --noproxy '*' -fsS --max-time 5 --resolve "gitlab.credits.com:80:$fake" http://gitlab.credits.com/origin)" = box-origin

if [ -r /etc/sing-box/box-process-probe ]; then
  # The process-routing VM module assigns router-probe to the unavailable AWG lane.
  systemctl is-active --quiet sing-box-process-policy.service
  read -r probe < /etc/sing-box/box-process-probe
  git init --quiet --bare "$tmp/repo.git"
  tree=$(git --git-dir="$tmp/repo.git" mktree </dev/null)
  commit=$(git -c user.name=Box -c user.email=box@example.test --git-dir="$tmp/repo.git" commit-tree "$tree" -m fixture)
  git --git-dir="$tmp/repo.git" update-ref refs/heads/fixture "$commit"
  git --git-dir="$tmp/repo.git" update-server-info
  # Name matching: a socket created by a routed process carries its lane mark (SO_MARK), an unlisted one does not.
  read_mark='import socket; print(socket.socket().getsockopt(socket.SOL_SOCKET, socket.SO_MARK))'
  control=$(python3 -c "$read_mark")
  # A process started under PID 1 is direct (DIRECT_MARK).
  test "$control" = "$((0x01450000))"
  expect_routed() {
    local mark
    mark=$("$@")
    test "$mark" != "$control"
    test "$((mark >> 16))" = "$((0x145))"
    test "$((mark & 0xffff))" != 0
  }
  printf '#!/usr/bin/env python3\n%s\n' "$read_mark" > "$tmp/router-script.py"
  printf '#!/usr/bin/env bash\npython3 -c "%s"\n' "$read_mark" > "$tmp/router-script.sh"
  chmod +x "$tmp/router-script.py" "$tmp/router-script.sh"
  expect_routed "$tmp/router-script.py"
  expect_routed python3 "$tmp/router-script.py"
  expect_routed "$tmp/router-script.sh"
  expect_routed bash "$tmp/router-script.sh"
  # A nixpkgs wrapper execs the real binary as ".name-wrapped".
  cp "$(readlink -f "$(command -v python3)")" "$tmp/.router-tool-wrapped"
  expect_routed "$tmp/.router-tool-wrapped" -c "$read_mark"
  cp "$(readlink -f "$(command -v bash)")" "$tmp/$probe"
  ref=$("$tmp/$probe" -c 'exec git ls-remote http://gitlab.credits.com/repo.git refs/heads/fixture')
  test "${ref%%$'\t'*}" = "$commit"
  cp "$(readlink -f "$(command -v python3)")" "$tmp/$probe"
  # The path goes through the environment: a probe name in argv would route this launcher too.
  PROBE="$tmp/$probe" python3 - <<'PY'
import os
import socket

with socket.create_connection(("127.0.0.1", 29921), timeout=2) as direct:
    direct.set_inheritable(True)
    probe = os.environ["PROBE"]
    script = r"""
import socket
import sys

with socket.socket(fileno=int(sys.argv[1])) as inherited:
    try:
        inherited.sendall(b"GET /origin HTTP/1.0\r\n\r\n")
    except PermissionError:
        pass
    else:
        raise SystemExit("protected process could send on an inherited direct socket")
"""
    os.execv(probe, [probe, "-c", script, str(direct.fileno())])
PY
fi

invocation=$(systemctl show "$tunnel" -p InvocationID --value)
systemctl start "$fetch"
test "$(systemctl show "$tunnel" -p InvocationID --value)" = "$invocation"
mv "$credential" "$credential.saved"
printf '%s\n' 'vless://bad-update' > "$credential"
if systemctl start "$fetch"; then exit 1; fi
cmp "$credential.saved" "$key"
test "$(systemctl show "$tunnel" -p InvocationID --value)" = "$invocation"
kill "$dns_pid"
wait "$dns_pid" || true
dns_pid=
if proxy http://gitlab.credits.com/origin; then exit 1; fi
test "$(proxy http://127.0.0.1:29921/origin)" = box-origin

kill "$server_pid"
wait "$server_pid" || true
server_pid=
if proxy http://gitlab.credits.com/origin; then exit 1; fi
test "$(proxy http://127.0.0.1:29921/origin)" = box-origin
