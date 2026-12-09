# shellcheck shell=bash
# backends: vm
# via puts a command in the chosen tunnel and does not move a process that is already in one.
[ -r /etc/sing-box/box-process-probe ] || exit 0
mapfile -t tunnels < <(via --list)
[ "${#tunnels[@]}" -ge 2 ]
mark() { # prints the SO_MARK of a socket made by "$@" run under PID 1
  systemd-run --quiet --wait --pipe "$@" python3 -c 'import socket; print(socket.socket().getsockopt(socket.SOL_SOCKET, socket.SO_MARK))'
}
test "$(mark via "${tunnels[0]}")" = "$((0x01450001))"
test "$(mark via "${tunnels[1]}")" = "$((0x01450002))"
test "$(mark via "${tunnels[0]}" via "${tunnels[1]}")" = "$((0x01450001))"
test "$(mark)" = "$((0x01450000))"
