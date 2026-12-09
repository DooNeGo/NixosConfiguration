# shellcheck shell=bash
# backends: vm
# The unit adds one source-specific policy rule for each family the profile has an address of, and removes them on stop.
[ -r /etc/sing-box/awg-post-start ] || exit 0
run_dir=/run/sing-box-awg-awg0
cleanup() {
  bash -e /etc/sing-box/awg-post-stop || true
  rm -f "$run_dir"/{address,address6}
}
trap cleanup EXIT
install -d -m 0755 "$run_dir"
printf '%s\n' 10.9.8.2 > "$run_dir/address"
printf '%s\n' fd00:9:8::2 > "$run_dir/address6"
bash -e /etc/sing-box/awg-post-start
ip -4 rule show | grep -q 'from 10.9.8.2 lookup 51900'
ip -6 rule show | grep -q 'from fd00:9:8::2 lookup 51900'
# A second start does not stack a duplicate.
bash -e /etc/sing-box/awg-post-start
test "$(ip -4 rule show | grep -c 'from 10.9.8.2 lookup 51900')" = 1
bash -e /etc/sing-box/awg-post-stop
if ip -4 rule show | grep -q 'from 10.9.8.2 lookup 51900' || ip -6 rule show | grep -q 'from fd00:9:8::2 lookup 51900'; then
  exit 1
fi
# A profile with no IPv6 address adds no IPv6 rule.
: > "$run_dir/address6"
bash -e /etc/sing-box/awg-post-start
ip -4 rule show | grep -q 'from 10.9.8.2 lookup 51900'
if ip -6 rule show | grep -q 'lookup 51900'; then exit 1; fi
