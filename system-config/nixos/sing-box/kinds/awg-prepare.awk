# Turns the provider's wg-quick profile into the one awg-quick runs: a private route table, one IPv4 address,
# an IPv4 default route, no DNS and no hooks. -v table=N mark=N addr=FILE dns=FILE; the files get the tunnel address
# and the first IPv4 DNS server, which sing-box reads. -v mark=N is the FwMark of the kernel transport, so the guard accepts it.
function trim(s) { gsub(/^[ \t]+|[ \t]+$/, "", s); return s }
function fail(msg) { print "awg-prepare: " msg > "/dev/stderr"; failed = 1; exit 1 }
function ipv4(s) { return s ~ /^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+(\/[0-9]+)?$/ }
{ sub(/\r$/, ""); sub(/[ \t]*#.*$/, "") }
/^[ \t]*$/ { next }
/^[ \t]*\[/ {
  section = tolower(trim($0)); gsub(/[\[\] ]/, "", section)
  if (section != "interface" && section != "peer") fail("unexpected section [" section "]")
  sections[section]++
  next
}
section == "" { fail("a line outside of a section") }
{
  eq = index($0, "=")
  if (eq == 0) fail("a line without =")
  key = tolower(trim(substr($0, 1, eq - 1)))
  value = trim(substr($0, eq + 1))
}
section == "peer" && key == "allowedips" { allowed++; text["peer"] = text["peer"] "AllowedIPs = 0.0.0.0/0\n"; next }
section == "interface" && key == "address" {
  n = split(value, parts, ",")
  for (i = 1; i <= n && cidr == ""; i++) if (ipv4(trim(parts[i]))) cidr = trim(parts[i])
  next
}
section == "interface" && key == "dns" {
  n = split(value, parts, /[ \t,]+/)
  for (i = 1; i <= n && dnsServer == ""; i++) if (ipv4(parts[i])) dnsServer = parts[i]
  next
}
section == "interface" && key ~ /^(table|fwmark|preup|postup|predown|postdown|saveconfig)$/ { next }
{ text[section] = text[section] trim($0) "\n" }
END {
  if (failed) exit 1
  if (sections["interface"] != 1 || sections["peer"] != 1) fail("expected exactly one [Interface] and one [Peer]")
  if (allowed != 1) fail("expected exactly one AllowedIPs line")
  if (cidr == "") fail("no IPv4 Address in [Interface]")
  if (cidr !~ /\//) cidr = cidr "/32"
  printf "[Interface]\nTable = %s\nFwMark = %s\nAddress = %s\n%s\n[Peer]\n%s", table, mark, cidr, text["interface"], text["peer"]
  sub(/\/.*/, "", cidr)
  print cidr > addr
  print dnsServer > dns
}
