# shellcheck shell=bash
# backends: vm
router=box-exit-router-$$
phone=box-exit-phone-$$
peer=box-exit-peer-$$
cleanup() {
  ip netns del "$router" 2>/dev/null || true
  ip netns del "$phone" 2>/dev/null || true
  ip netns del "$peer" 2>/dev/null || true
}
trap cleanup EXIT
for namespace in "$router" "$phone" "$peer"; do
  ip netns add "$namespace"
done

link() {
  local router_if=$1 other_ns=$2 other_if=$3 router_ip=$4 other_ip=$5
  ip -n "$router" link add "$router_if" type veth peer name "$other_if" netns "$other_ns"
  ip -n "$router" address add "$router_ip/30" dev "$router_if"
  ip -n "$other_ns" address add "$other_ip/30" dev "$other_if"
  ip -n "$router" link set "$router_if" up
  ip -n "$other_ns" link set "$other_if" up
}
link tailscale0 "$phone" eth0 192.0.2.1 192.0.2.2
link uplink0 "$peer" eth0 192.0.2.5 192.0.2.6
link sbtun-router "$peer" eth1 192.0.2.9 192.0.2.10

destination=198.19.0.42
ip -n "$peer" link set lo up
ip -n "$peer" address add "$destination/32" dev lo
ip -n "$peer" route add default via 192.0.2.5
ip -n "$phone" route add default via 192.0.2.1
ip -n "$router" route add default via 192.0.2.6
ip netns exec "$router" sysctl -qw net.ipv4.ip_forward=1

# Give Tailscale's usual policy priority a competing route to the uplink.
ip -n "$router" route add 192.0.2.0/30 dev tailscale0 table 52
ip -n "$router" route add default via 192.0.2.6 table 52
ip -n "$router" rule add priority 5270 lookup 52
probe() { ip netns exec "$phone" ping -n -c 1 -W 1 "$1"; }
probe 192.0.2.6
probe "$destination"
nft list table inet sing-box-guard | ip netns exec "$router" nft -f -
probe 192.0.2.6
if probe "$destination" || ip netns exec "$router" ping -n -c 1 -W 1 "$destination"; then
  echo "Fake-IP escaped over the uplink" >&2
  exit 1
fi
ip -n "$router" route add 198.18.0.0/15 via 192.0.2.10 table 51821
ip -n "$router" rule add to 198.18.0.0/15 priority 5200 lookup 51821
ip -n "$peer" route replace default via 192.0.2.9
probe "$destination"
ip -n "$router" -4 route get "$destination" | grep -qw sbtun-router

ip -n "$phone" -6 address add 2001:db8:0:1::2/64 dev eth0 nodad
ip -n "$router" -6 address add 2001:db8:0:1::1/64 dev tailscale0 nodad
ip -n "$router" -6 address add 2001:db8:0:2::1/64 dev uplink0 nodad
ip -n "$peer" -6 address add 2001:db8:0:2::2/64 dev eth0 nodad
ip -n "$phone" -6 route add default via 2001:db8:0:1::1
ip -n "$peer" -6 route add default via 2001:db8:0:2::1
ip netns exec "$router" sysctl -qw net.ipv6.conf.all.forwarding=1
ip netns exec "$phone" ping -6 -n -c 1 -W 1 2001:db8:0:2::2

destination6=fd66::42
ip -n "$peer" -6 address add "$destination6/128" dev lo nodad
ip -n "$router" -6 route add default via 2001:db8:0:2::2
probe6() { ip netns exec "$1" ping -6 -n -c 1 -W 1 "$destination6"; }
ip netns exec "$router" nft delete table inet sing-box-guard
probe6 "$phone"
probe6 "$router"
nft list table inet sing-box-guard | ip netns exec "$router" nft -f -
if probe6 "$phone" || probe6 "$router"; then
  echo "IPv6 Fake-IP escaped over the uplink" >&2
  exit 1
fi

ip -n "$router" -6 address add 2001:db8:0:3::1/64 dev sbtun-router nodad
ip -n "$peer" -6 address add 2001:db8:0:3::2/64 dev eth1 nodad
ip -n "$router" -6 route add fd66::/48 via 2001:db8:0:3::2 table 51821
ip -n "$router" -6 rule add to fd66::/48 priority 5200 lookup 51821
ip -n "$peer" -6 route replace default via 2001:db8:0:3::1
probe6 "$phone"
probe6 "$router"
