# shellcheck shell=bash
# backends: vm
# With sing-box stopped a routed process is dropped and a process started under PID 1 stays direct.
[ -r /etc/sing-box/box-process-probe ] || exit 0
read -r probe < /etc/sing-box/box-process-probe
tmp=$(mktemp -d)
cleanup() {
  systemctl start sing-box.service
  rm -rf -- "$tmp"
}
trap cleanup EXIT
cp "$(readlink -f "$(command -v python3)")" "$tmp/$probe"
# 10.0.2.2 is the VM gateway: not loopback, so the marked packet must take the lane or the uplink.
connect='import socket; socket.create_connection(("10.0.2.2", 1), timeout=3)'
test "$(systemd-run --quiet --wait --pipe python3 -c 'import socket; print(socket.socket().getsockopt(socket.SOL_SOCKET, socket.SO_MARK))')" = "$((0x01450000))"
systemctl stop sing-box.service
direct=$(python3 -c "$connect" 2>&1 || true)
routed=$("$tmp/$probe" -c "$connect" 2>&1 || true)
grep -q ConnectionRefusedError <<<"$direct"
grep -q TimeoutError <<<"$routed"
