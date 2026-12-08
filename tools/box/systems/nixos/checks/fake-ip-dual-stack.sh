# shellcheck shell=bash
# backends: vm
# A name reaches a local origin over Fake-IP in both families, also while Tailscale's exit-node table catches
# everything else: the system TCP stack of the TUN hands each connection back to the kernel from the TUN subnet.
[ -r /etc/sing-box/box-process-probe ] || exit 0
link=boxorigin0
exit_link=boxexit0
# Stands in for Tailscale's table 52 and rule 5270 without touching them when a real tailscaled runs.
exit_table=5265
tmp=$(mktemp -d)
cleanup() {
  if [ -n "${http_pid:-}" ]; then kill "$http_pid" 2>/dev/null || true; fi
  if [ -n "${dns_pid:-}" ]; then kill "$dns_pid" 2>/dev/null || true; fi
  for family in -4 -6; do
    ip "$family" rule del priority "$exit_table" lookup "$exit_table" 2>/dev/null || true
    ip "$family" route flush table "$exit_table" 2>/dev/null || true
  done
  ip link del "$exit_link" 2>/dev/null || true
  ip link del "$link" 2>/dev/null || true
  rm -rf -- "$tmp"
}
trap cleanup EXIT

ip link add "$link" type dummy
ip link set "$link" up
ip address add 192.0.2.80/32 dev "$link"
ip address add 192.0.2.53/32 dev "$link"
ip -6 address add 2001:db8:42::10/128 dev "$link" nodad
printf '%s\n' box-origin > "$tmp/origin"
python3 -c 'import http.server, socket, sys
class Server(http.server.ThreadingHTTPServer):
    address_family = socket.AF_INET6
    def server_bind(self):
        self.socket.setsockopt(socket.IPPROTO_IPV6, socket.IPV6_V6ONLY, 0)
        super().server_bind()
handler = lambda *a: http.server.SimpleHTTPRequestHandler(*a, directory=sys.argv[1])
Server(("::", 29930), handler).serve_forever()' "$tmp" &
http_pid=$!
dnsmasq --no-daemon --no-resolv --no-hosts --bind-interfaces --listen-address=192.0.2.53 \
  --address=/origin.box.test/192.0.2.80 --address=/origin.box.test/2001:db8:42::10 &
dns_pid=$!
# The uplink resolver of the direct outbound follows the link DNS of resolved.
resolvectl dns "$link" 192.0.2.53

fetch() {
  local family=$1 fake
  fake=$(resolvectl query --cache=no -t "$family" origin.box.test | grep -oE '198\.1[89]\.[0-9.]+|fd66::[0-9a-f:]+' | head -1)
  [ "$family" = AAAA ] && fake="[$fake]"
  curl -fsS --max-time 5 --resolve "origin.box.test:29930:$fake" http://origin.box.test:29930/origin
}
for _ in {1..30}; do
  if [ "$(fetch A 2>/dev/null)" = box-origin ]; then break; fi
  sleep 0.2
done
test "$(fetch A)" = box-origin
test "$(fetch AAAA)" = box-origin

# Tailscale's exit node: a default route and throw routes for the local subnets.
ip link add "$exit_link" type dummy
ip link set "$exit_link" up
for family in -4 -6; do
  ip "$family" route add default dev "$exit_link" table "$exit_table"
  ip "$family" rule add priority "$exit_table" lookup "$exit_table"
done
ip -4 route add throw 172.19.0.0/30 table "$exit_table"
ip -6 route add throw fd65::/126 table "$exit_table"
test "$(fetch A)" = box-origin
test "$(fetch AAAA)" = box-origin
