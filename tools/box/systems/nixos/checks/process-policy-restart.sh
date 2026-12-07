# shellcheck shell=bash
# backends: vm
# The loader leaves exactly one set of hooks after a restart over live hooks, a lost pin and removed pins.
[ -r /etc/sing-box/box-process-probe ] || exit 0
unit=sing-box-process-policy.service
start=$(systemctl show -p ExecStart --value $unit | sed -n 's/.*argv\[\]=\(.*\) ; ignore_errors.*/\1/p')
stop=$(systemctl show -p ExecStop --value $unit | sed -n 's/.*argv\[\]=\(.*\) ; ignore_errors.*/\1/p')
bpftool=$(sed -n 's/.*--bpftool \([^ ]*\).*/\1/p' <<<"$start")
hooks() {
  "$bpftool" -j cgroup show /sys/fs/cgroup | python3 -c 'import json, sys
names = {"socket_created", "connect4", "connect6", "sendmsg4", "sendmsg6"}
print(sum(entry["name"] in names for entry in json.load(sys.stdin)))'
}
trap 'systemctl restart $unit' EXIT
$start
test "$(hooks)" = 5
rm /sys/fs/bpf/sing-box-router/programs/connect4
$stop
test "$(hooks)" = 0
$start
rm -r /sys/fs/bpf/sing-box-router
$start
test "$(hooks)" = 5
