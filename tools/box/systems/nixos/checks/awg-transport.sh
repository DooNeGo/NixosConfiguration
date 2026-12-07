# shellcheck shell=bash
# backends: vm
# With process routing on, the guard drops unmarked local UDP, so the kernel transport of AmneziaWG needs the FwMark the profile preparation sets.
[ -r /etc/sing-box/box-process-probe ] || exit 0
namespace=box-awg-transport-$$
dir=$(mktemp -d)
cleanup() {
  awg-quick down "$dir/awgt.conf" 2>/dev/null || true
  ip rule del from 10.9.9.2 lookup 51999 priority 5001 2>/dev/null || true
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
ip netns exec "$namespace" awg set awgp listen-port 51820 private-key <(echo "$peer_key") \
  peer "$(awg pubkey <<<"$host_key")" allowed-ips 10.9.9.2/32
ip -n "$namespace" link set awgp up
ip -n "$namespace" route add 10.9.9.2 dev awgp

printf '[Interface]\nPrivateKey = %s\nAddress = 10.9.9.2/32\nDNS = 10.9.9.1\n[Peer]\nPublicKey = %s\nAllowedIPs = 0.0.0.0/0\nEndpoint = 10.9.1.1:51820\n' \
  "$host_key" "$(awg pubkey <<<"$peer_key")" > "$dir/profile"
awk -v table=51999 -v addr="$dir/address" -v dns="$dir/dns" -v mark=21299200 -f /etc/sing-box/awg-prepare.awk "$dir/profile" > "$dir/awgt.conf"
awg-quick up "$dir/awgt.conf"
ip rule add from 10.9.9.2 lookup 51999 priority 5001
ping -c 3 -W 2 -I 10.9.9.2 10.9.9.1
[ "$(awg show awgt latest-handshakes | awk '{ print $2 }')" -gt 0 ]
