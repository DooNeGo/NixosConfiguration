# shellcheck shell=bash
# backends: vm
# With process routing on, the guard drops unmarked local UDP, so the kernel transport of AmneziaWG needs the FwMark the profile preparation sets.
[ -r /etc/sing-box/box-process-probe ] || exit 0
namespace=box-awg-transport-$$
dir=$(mktemp -d)
cleanup() {
  awg-quick down "$dir/awgt.conf" 2>/dev/null || true
  ip rule del from 10.9.9.2 lookup 51999 priority 5001 2>/dev/null || true
  ip -6 rule del from fd00:9::2 lookup 51999 priority 5001 2>/dev/null || true
  ip link del veth-awgt 2>/dev/null || true
  ip netns del "$namespace" 2>/dev/null || true
  rm -rf -- "$dir"
}
trap cleanup EXIT
host_key=$(awg genkey)
peer_key=$(awg genkey)
ip netns add "$namespace"
ip link add veth-awgt type veth peer name eth0 netns "$namespace"
ip addr add 10.9.1.2/30 dev veth-awgt
ip link set veth-awgt up
ip -n "$namespace" addr add 10.9.1.1/30 dev eth0
ip -n "$namespace" link set eth0 up
ip -n "$namespace" link add awgp type amneziawg
ip -n "$namespace" addr add 10.9.9.1/32 dev awgp
ip -n "$namespace" addr add fd00:9::1/128 dev awgp
ip netns exec "$namespace" awg set awgp listen-port 51820 private-key <(echo "$peer_key") \
  peer "$(awg pubkey <<<"$host_key")" allowed-ips 10.9.9.2/32,fd00:9::2/128
ip -n "$namespace" link set awgp up
ip -n "$namespace" route add 10.9.9.2 dev awgp
ip -n "$namespace" -6 route add fd00:9::2 dev awgp

printf '[Interface]\nPrivateKey = %s\nAddress = 10.9.9.2/32, fd00:9::2/128\nDNS = 10.9.9.1\n[Peer]\nPublicKey = %s\nAllowedIPs = 0.0.0.0/0, ::/0\nEndpoint = 10.9.1.1:51820\n' \
  "$host_key" "$(awg pubkey <<<"$peer_key")" > "$dir/profile"
python3 -B /etc/sing-box/awg-prepare.py "$dir/profile" --table 51999 --mark 21299200 --address4 "$dir/address" \
  --address6 "$dir/address6" --dns "$dir/dns" > "$dir/awgt.conf"
awg-quick up "$dir/awgt.conf"
ip rule add from 10.9.9.2 lookup 51999 priority 5001
ip -6 rule add from fd00:9::2 lookup 51999 priority 5001
# The prepared profile gives each family its address and its default route in the private table.
test "$(cat "$dir/address")" = 10.9.9.2
test "$(cat "$dir/address6")" = fd00:9::2
ip -4 route show table 51999 | grep -q '^default dev awgt'
ip -6 route show table 51999 | grep -q '^default dev awgt'
ping -c 3 -W 2 -I 10.9.9.2 10.9.9.1
ping -6 -c 3 -W 2 -I fd00:9::2 fd00:9::1
[ "$(awg show awgt latest-handshakes | awk '{ print $2 }')" -gt 0 ]
