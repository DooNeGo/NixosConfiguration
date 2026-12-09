# shellcheck shell=bash
# backends: vm
namespace=box-awg-peer-$$
profile=$(mktemp -d)
cleanup() {
  if [ -n "${dns_pid:-}" ]; then kill "$dns_pid" 2>/dev/null || true; fi
  if [ -n "${http_pid:-}" ]; then kill "$http_pid" 2>/dev/null || true; fi
  if [ -n "${http6_pid:-}" ]; then kill "$http6_pid" 2>/dev/null || true; fi
  ip link del awg0 2>/dev/null || true
  ip netns del "$namespace" 2>/dev/null || true
  rm -f /run/sing-box-awg-awg0/{address,dns}
  rm -rf -- "$profile"
  systemctl restart sing-box.service
}
trap cleanup EXIT
ip netns add "$namespace"
ip link add awg0 type veth peer name eth0 netns "$namespace"
ip addr add 10.8.1.2/30 dev awg0
ip link set awg0 up
ip -n "$namespace" addr add 10.8.1.1/30 dev eth0
ip -n "$namespace" link set eth0 up
install -d -m 0755 /run/sing-box-awg-awg0
printf '%s\n' 10.8.1.2 > /run/sing-box-awg-awg0/address
printf '%s\n' 10.8.1.1 > /run/sing-box-awg-awg0/dns
printf '%s\n' box-awg > "$profile/origin"
ip netns exec "$namespace" dnsmasq --no-daemon --no-resolv --no-hosts \
  --bind-interfaces --listen-address=10.8.1.1 --address=/openai.com/10.8.1.1 &
dns_pid=$!
ip netns exec "$namespace" busybox httpd -f -p 10.8.1.1:29922 -h "$profile" &
http_pid=$!
systemctl restart sing-box.service

proxy() { curl --fail --silent --show-error --max-time 4 --noproxy "" -x http://127.0.0.1:2080 http://openai.com:29922/origin; }
for _ in {1..20}; do
  if body=$(proxy) && [ "$body" = box-awg ]; then break; fi
  sleep 0.2
done
test "$(proxy)" = box-awg
fake=$(getent ahostsv4 openai.com | awk 'NR == 1 { print $1 }')
ip -4 route get "$fake" | grep -qw sbtun-router
test "$(curl --noproxy '*' -fsS --max-time 5 --resolve "openai.com:29922:$fake" http://openai.com:29922/origin)" = box-awg
fake6=$(getent ahostsv6 openai.com | awk 'NR == 1 { print $1 }')
[[ "$fake6" == fd66:* ]]
ip -6 route get "$fake6" | grep -qw sbtun-router
fake_ip6() { curl -6 --noproxy '*' -fsS --max-time 5 --resolve "openai.com:29922:[$fake6]" http://openai.com:29922/origin; }
test "$(fake_ip6)" = box-awg

# A routed process takes its lane (a system-stack TUN) to numeric addresses: TCP and UDP on IPv4, TCP on IPv6. The lane
# subnet's own hand-back route is what this covers; the guard drops the packet if it leaves anywhere but the lane.
if [ -r /etc/sing-box/box-process-probe ]; then
  read -r probe < /etc/sing-box/box-process-probe
  cp "$(readlink -f "$(command -v python3)")" "$profile/$probe"
  ip -6 addr add fd00:8:1::2/64 dev awg0 nodad
  ip -n "$namespace" -6 addr add fd00:8:1::1/64 dev eth0 nodad
  ip netns exec "$namespace" python3 -m http.server 29924 --bind fd00:8:1::1 --directory "$profile" >/dev/null 2>&1 &
  http6_pid=$!
  fetch='import sys, urllib.request; print(urllib.request.urlopen(sys.argv[1], timeout=4).read().decode().strip())'
  query='import socket
s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
s.settimeout(4)
s.sendto(bytes.fromhex("beef0100000100000000000006") + b"openai" + bytes.fromhex("03") + b"com" + bytes.fromhex("0000010001"), ("10.8.1.1", 53))
print(s.recv(512).hex()[:4])'
  lane() { "$profile/$probe" -c "$@"; }
  for _ in {1..20}; do
    if [ "$(lane "$fetch" http://10.8.1.1:29922/origin 2>/dev/null)" = box-awg ]; then break; fi
    sleep 0.2
  done
  test "$(lane "$fetch" http://10.8.1.1:29922/origin)" = box-awg
  test "$(lane "$query")" = beef
  for _ in {1..20}; do
    if [ "$(lane "$fetch" "http://[fd00:8:1::1]:29924/origin" 2>/dev/null)" = box-awg ]; then break; fi
    sleep 0.2
  done
  test "$(lane "$fetch" "http://[fd00:8:1::1]:29924/origin")" = box-awg
fi

ip link set awg0 down
if proxy || fake_ip6; then exit 1; fi
ip link set awg0 up
test "$(proxy)" = box-awg
test "$(fake_ip6)" = box-awg

kill "$dns_pid"
wait "$dns_pid" || true
dns_pid=
if proxy || fake_ip6; then exit 1; fi
systemctl is-active --quiet sing-box.service
