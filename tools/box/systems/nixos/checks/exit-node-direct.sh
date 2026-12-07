# shellcheck shell=bash
# backends: vm
# With process routing on, direct traffic enters sing-box; it has to follow a host-wide exit node like any other process.
[ -r /etc/sing-box/box-process-probe ] || exit 0
namespace=box-exit-direct-$$
dir=$(mktemp -d)
cleanup() {
  ip rule del priority 5270 lookup 5270 2>/dev/null || true
  ip link del veth-exitd 2>/dev/null || true
  ip netns del "$namespace" 2>/dev/null || true
  if [ -n "${http_pid:-}" ]; then kill "$http_pid" 2>/dev/null || true; fi
  rm -rf -- "$dir"
}
trap cleanup EXIT
ip netns add "$namespace"
ip link add veth-exitd type veth peer name eth0 netns "$namespace"
ip addr add 10.9.2.2/30 dev veth-exitd
ip link set veth-exitd up
ip -n "$namespace" addr add 10.9.2.1/30 dev eth0
ip -n "$namespace" addr add 192.0.2.77/32 dev lo
ip -n "$namespace" link set eth0 up
ip -n "$namespace" link set lo up
ip -n "$namespace" route add default via 10.9.2.2
# Stands in for Tailscale's table 52 with an exit node: every unmarked destination goes to the namespace.
ip route add default via 10.9.2.1 dev veth-exitd table 5270
ip rule add priority 5270 lookup 5270
echo exit > "$dir/origin"
ip netns exec "$namespace" busybox httpd -f -p 192.0.2.77:29923 -h "$dir" &
http_pid=$!
fetch() { curl --fail --silent --max-time 3 --noproxy "" -x http://127.0.0.1:2080 http://192.0.2.77:29923/origin; }
for _ in {1..20}; do
  if [ "$(fetch)" = exit ]; then break; fi
  sleep 0.3
done
test "$(fetch)" = exit
