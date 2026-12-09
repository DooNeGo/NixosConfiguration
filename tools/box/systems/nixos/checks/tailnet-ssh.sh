# shellcheck shell=bash
# backends: vm
# Opt-in (tailnet-test.nix): the real tailscale module joins a local Headscale tailnet with the router enabled.
[ -r /etc/sing-box/box-tailnet-test ] || exit 0
second=/run/ts2/socket
cleanup() {
  systemctl start sing-box-process-policy.service sing-box.service
  # The TUN links lose carrier with sing-box; the start can need a second try, and the next check needs it up.
  for _ in $(seq 30); do
    systemctl is-active --quiet sing-box.service && break
    sleep 1
  done
  if [ -n "${second_pid:-}" ]; then kill "$second_pid" 2>/dev/null || true; fi
  ip netns del ts2 2>/dev/null || true
  ip link del vts2 2>/dev/null || true
}
trap cleanup EXIT
ts2() { ip netns exec ts2 tailscale --socket="$second" "$@"; }

# The second node runs in a namespace behind the veth vts2 (10.77.0.1 here, 10.77.0.2 there) with its own tun device.
ip netns add ts2
ip link add vts2 type veth peer name vts2p netns ts2
ip addr add 10.77.0.1/24 dev vts2
ip link set vts2 up
ip -n ts2 addr add 10.77.0.2/24 dev vts2p
ip -n ts2 link set vts2p up
ip -n ts2 link set lo up

for _ in $(seq 50); do
  curl -fsS http://127.0.0.1:8080/health >/dev/null 2>&1 && break
  sleep 0.2
done
headscale users create box >/dev/null
key=$(headscale preauthkeys create --user 1 --reusable --expiration 1h)
tailscale up --login-server http://10.77.0.1:8080 --auth-key "$key" --hostname box1 --accept-dns=true
mkdir -p /run/ts2
ip netns exec ts2 tailscaled --socket="$second" --state=mem: --port=41642 >/dev/null 2>&1 &
second_pid=$!
for _ in $(seq 50); do [ -S "$second" ] && break; sleep 0.2; done
ts2 up --login-server http://10.77.0.1:8080 --auth-key "$key" --hostname box2 --accept-dns=false
ip1=$(tailscale ip -4)
ip2=$(ts2 ip -4)
# The peer is "unknown" until the coordination server has sent the new netmap.
for _ in $(seq 30); do
  tailscale ping --c 1 --timeout 2s "$ip2" >/dev/null 2>&1 && break
  sleep 1
done
tailscale ping --c 1 --timeout 2s "$ip2" >/dev/null

# MagicDNS: the tailnet name resolves on tailscale0 next to the catch-all route, not to a Fake-IP.
resolvectl domain tailscale0 | grep -q tailnet.test
test "$(getent ahostsv4 box2.tailnet.test | awk 'NR == 1 { print $1 }')" = "$ip2"
ip -4 route get "$ip2" | grep -qw tailscale0
# A routed process (the AWG lane mark) still reaches the tailnet directly; every other destination takes its lane.
ip -4 route get "$ip2" mark "$((0x01450001))" | grep -qw tailscale0
ip -4 route get 192.0.2.1 mark "$((0x01450001))" | grep -qw sbproc1
# The guard lets the routed packet leave on tailscale0: a dropped packet fails connect() at once with EPERM.
if [ -r /etc/sing-box/box-process-probe ]; then
  read -r probe < /etc/sing-box/box-process-probe
  probe_dir=$(mktemp -d)
  cp "$(readlink -f "$(command -v python3)")" "$probe_dir/$probe"
  "$probe_dir/$probe" -c "import errno, socket, sys
s = socket.socket()
s.settimeout(2)
sys.exit(1 if s.connect_ex(('$ip2', 22)) == errno.EPERM else 0)"
  rm -rf -- "$probe_dir"
fi

# Inbound: sshd answers the other node; it is a child of PID 1 and its reply leaves on tailscale0.
banner=$(ip netns exec ts2 python3 -c "import socket; print(socket.create_connection(('$ip1', 22), timeout=6).recv(4).decode())")
test "$banner" = SSH-

# A dead sing-box must not cut the tailnet: the names, the route and sshd stay as they are.
systemctl stop sing-box.service
test "$(getent ahostsv4 box2.tailnet.test | awk 'NR == 1 { print $1 }')" = "$ip2"
ip -4 route get "$ip2" | grep -qw tailscale0
tailscale ping --c 1 --timeout 5s "$ip2" >/dev/null
banner=$(ip netns exec ts2 python3 -c "import socket; print(socket.create_connection(('$ip1', 22), timeout=6).recv(4).decode())")
test "$banner" = SSH-

# Without the hooks the guard still drops unmarked traffic, but tailscaled marks its own sockets: the tailnet stays up
# and sshd keeps answering, also after tailscaled restarts.
systemctl stop sing-box-process-policy.service
systemctl restart tailscaled.service
for _ in $(seq 30); do
  tailscale ping --c 1 --timeout 2s "$ip2" >/dev/null 2>&1 && break
  sleep 1
done
tailscale ping --c 1 --timeout 2s "$ip2" >/dev/null
banner=$(ip netns exec ts2 python3 -c "import socket; print(socket.create_connection(('$ip1', 22), timeout=6).recv(4).decode())")
test "$banner" = SSH-
