#!/bin/sh
# Development only. The CI parent creates a fresh private network and PID namespace.
set -eu
[ "$$" = 1 ] && [ "$(readlink /proc/self/ns/net)" != "${1:?parent network namespace required}" ] ||
  { echo 'Run through the CI unshare command, never on a router.' >&2; exit 1; }

ROOT="$(pwd)"
box="$(mktemp -d)"
trap 'rm -rf "$box"' 0
ip link set lo up
ip link add br-lan type dummy
ip address add 192.0.2.1/24 dev br-lan
ip link set br-lan up
ip link add usque0 type dummy
ip link set usque0 up

# Load the shipping CGI and scripts from a private installation with synthetic OS discovery.
. "$ROOT/tests/cgi-fixture.sh"
setup_cgi
printf 'LAN_SUBNET="192.0.2.0/24"\nMOD_D2K="0"\n' > "$FSR_CONF"
printf '198.51.100.0/24\n' > "$FSR_PRESETS/custom.list"
printf '192.0.2.4\n' > "$FSR_PRESETS/exclude_clients.list"
routes="$FSR_SCRIPTS/routes-sync.sh"
manager="$FSR_SCRIPTS/opera-proxy.sh"

nft add table inet fsr_test_peer
nft add chain inet fsr_test_peer untouched
peer="$(nft list table inet fsr_test_peer)"
nft add table inet fsr_masque
if "$routes" fw; then echo 'foreign table overwritten' >&2; exit 1; fi
nft list table inet fsr_masque >/dev/null
nft delete table inet fsr_masque

# Idempotent reload, NAT, MSS, counter, route and removal against real Linux kernel APIs.
"$routes" up
"$routes" up
nft list table inet fsr_masque > "$box/nft"
grep -q 'masquerade' "$box/nft"
grep -q 'maxseg size set 1240' "$box/nft"
[ "$(grep -c 'fsr-masque-forward' "$box/nft")" = 1 ]
ip -4 route show table 199 | grep -q 'default dev usque0'
[ "$(ip -4 rule show | grep -c '198.51.100.0/24 lookup 199')" = 1 ]
ip -4 rule show | grep -q 'from 192.0.2.4 lookup main'
# Neither interface callbacks nor a firewall reload can cancel Fail-Open.
touch "$FSR_RUN/usque-failopen"
"$routes" down
for action in up reconcile fw; do
  "$routes" "$action"
  if ip -4 rule show | grep -q '198.51.100.0/24 lookup 199'; then exit 1; fi
  if nft list table inet fsr_masque >/dev/null 2>&1; then exit 1; fi
done
FSR_WARP_RECOVER=1 "$routes" up
rm "$FSR_RUN/usque-failopen"
ip -4 rule show | grep -q '198.51.100.0/24 lookup 199'
nft list table inet fsr_masque >/dev/null
fsr_cache_warp_trace usque0 "$(printf 'warp=on\nloc=NL\ncolo=AMS\n')"

# CGI checks using real jq. No external DNS, proxy account or network required.

cgi GET status
jq -e '.system.platform=="openwrt" and .usque.loc=="NL" and .usque.colo=="AMS" and .opera.installed==false' "$box/json" >/dev/null
cgi GET opera_status
jq -e '.opera.enabled==0 and .opera.region=="EU" and (.opera.running | not)' "$box/json" >/dev/null
cgi GET opera_enable
expect_failure 405
cgi POST opera_enable '{"enable":1}'
expect_failure 403
bearer="Bearer fixture-token"
origin=http://elsewhere
cgi POST opera_region '{"region":"AS"}'
expect_failure 403
origin=http://router
for body in '{"region":"AS!"}' '{"region":"as"}' '{"region":"EU"}{}' '{}' 'null' 'invalid'; do
  cgi POST opera_region "$body"
  expect_failure 400
done
cgi POST opera_enable '{"enable":"true"}'
expect_failure 400
cgi POST opera_enable '{"enable":true}'
expect_failure 503
[ ! -e "$FSR_RUN/arm.state" ]
TEST_PLATFORM=keenetic_entware
cgi POST opera_region '{"region":"AM"}'
expect_failure 403
token=fixture-token
cgi POST opera_region '{"region":"AM"}'
jq -e '.opera.region=="AM" and .opera.enabled==0' "$box/json" >/dev/null
confirm_change
TEST_PLATFORM=openwrt
token=""

# A real, inert loopback listener stands in for the user-supplied binary.
cc -Wall -Wextra -Werror "$ROOT/tests/opera-listener.c" -o "$FSR_BIN/opera-proxy"
"$FSR_BIN/opera-proxy" -bind-address 127.0.0.1:18080 -country EU &
peer_pid=$!
sleep 1
cgi POST opera_enable '{"enable":1,"region":"EU"}'
expect_failure 409
kill -0 "$peer_pid"
kill "$peer_pid"
wait "$peer_pid" 2>/dev/null || true
[ ! -e "$FSR_RUN/arm.state" ]
cgi POST opera_enable '{"enable":1,"region":"EU"}'
jq -e '.opera.running and .opera.active_region=="EU"' "$box/json" >/dev/null
confirm_change
old_pid="$(cat "$FSR_RUN/opera-proxy.pid")"
"$manager" apply
[ "$(cat "$FSR_RUN/opera-proxy.pid")" = "$old_pid" ]
cgi POST opera_region '{"region":"AS"}'
jq -e '.opera.running and .opera.active_region=="AS"' "$box/json" >/dev/null
confirm_change
[ "$(cat "$FSR_RUN/opera-proxy.pid")" != "$old_pid" ]
cgi POST opera_enable '{"enable":false}'
jq -e '.opera.enabled==0 and .opera.region=="AS" and (.opera.running|not)' "$box/json" >/dev/null
confirm_change
[ ! -e "$FSR_RUN/opera-proxy.pid" ]
if grep -q ':46A0 .* 0A ' /proc/net/tcp; then exit 1; fi

# Exercise the actual loopback socket, process start time and automatic marker.
echo 'OPERA_AUTO_FALLBACK="1"' >> "$FSR_CONF"
touch "$FSR_RUN/usque-failopen"
"$manager" fallback
"$manager" status | jq -e '.fallback_active and .running and .active_region=="AS" and .enabled==0' >/dev/null
auto_pid="$(cat "$FSR_RUN/opera-proxy.pid")"
"$manager" fallback
[ "$auto_pid" = "$(cat "$FSR_RUN/opera-proxy.pid")" ]
rm "$FSR_RUN/usque-failopen"
"$manager" recover
[ ! -e "$FSR_RUN/opera-auto" ] && [ ! -e "$FSR_RUN/opera-proxy.pid" ] || exit 1
if grep -q ':46A0 .* 0A ' /proc/net/tcp; then exit 1; fi
"$manager" start EU
manual_pid="$(cat "$FSR_RUN/opera-proxy.pid")"
touch "$FSR_RUN/usque-failopen"
"$manager" fallback
rm "$FSR_RUN/usque-failopen"
"$manager" recover
[ "$manual_pid" = "$(cat "$FSR_RUN/opera-proxy.pid")" ]
"$manager" status | jq -e '.running and (.fallback_active|not) and .active_region=="EU"' >/dev/null
"$manager" stop
echo 'OPERA_AUTO_FALLBACK="0"' >> "$FSR_CONF"
echo 'PASS: Fail-Open route guards, real Opera fallback and manual listener preservation'

# Same priority, table and even interface do not establish FSR ownership.
ip rule add from 192.0.2.0/24 to 203.0.113.44 lookup 199 priority 1500
ip rule add from 192.0.2.9 lookup main priority 1490
echo 192.0.2.9 >> "$FSR_PRESETS/exclude_clients.list"
ip route add default dev usque0 metric 202 table 199
echo 'ROUTE_TABLE="198"' >> "$FSR_CONF"
ip link set usque0 down
if "$routes" up; then echo 'expected fail-open' >&2; exit 1; fi
"$routes" down
if nft list table inet fsr_masque >/dev/null 2>&1; then exit 1; fi
ip rule show > "$box/remaining"
grep -q 'to 203.0.113.44 lookup 199' "$box/remaining"
grep -q 'from 192.0.2.9 lookup main' "$box/remaining"
if grep -Eq 'to 198.51.100.0/24 lookup 199|from 192.0.2.4 lookup main' "$box/remaining"; then exit 1; fi
ip rule del from 192.0.2.0/24 to 203.0.113.44 lookup 199 priority 1500
ip rule del from 192.0.2.9 lookup main priority 1490
# A link-down event may remove the kernel route. Test explicit coexistence
# on a live link as well.
ip link set usque0 up
ip route del default dev usque0 metric 202 table 199 2>/dev/null || true
echo 'ROUTE_TABLE="199"' >> "$FSR_CONF"
"$routes" up
ip route add default dev usque0 metric 202 table 199
"$routes" down
ip route show table 199 > "$box/remaining"
grep -q 'metric 202' "$box/remaining"
if grep -q 'metric 19900' "$box/remaining"; then exit 1; fi
ip route del default dev usque0 metric 202 table 199
ip link set usque0 down
[ "$peer" = "$(nft list table inet fsr_test_peer)" ]
[ ! -e "$FSR_RUN/usque-loc" ]
echo 'PASS: isolated nftables, policy routes, CGI/CSRF and Opera lifecycle'
# BusyBox ash can run its own ip applet before a mock in PATH. Seed an actual
# competing route and verify that neither installer nor uninstaller changes it.
ip route add 203.0.113.0/24 dev br-lan table 199
sh tests/install-smoke.sh "$1"
ip route show table 199 | grep -Fq '203.0.113.0/24 dev br-lan'
[ "$peer" = "$(nft list table inet fsr_test_peer)" ]
# Probe an actual CGI endpoint over loopback in the private network namespace.
mkdir -p "$box/probe/cgi-bin"
cat > "$box/probe/cgi-bin/api.cgi" <<'PROBE'
#!/bin/sh
if [ "$QUERY_STRING" != 'action=status&lite=1' ]; then exit 1; fi
printf 'Content-Type: application/json\r\n\r\n'
PROBE
printf 'echo %s\n' "'{\"ok\":true,\"version\":\"$FSR_VERSION\"}'" >> "$box/probe/cgi-bin/api.cgi"
printf 'echo hit >> "%s/probe.log"\n' "$box" >> "$box/probe/cgi-bin/api.cgi"
chmod 755 "$box/probe/cgi-bin/api.cgi"
busybox httpd -f -p 127.0.0.1:18095 -h "$box/probe" &
web_pid=$!
(
  . "$FSR_SCRIPTS/updater.sh"
  FSR_PORT=18095
  fsr_update_panel_ready "$FSR_VERSION"
)
kill "$web_pid"
wait "$web_pid" 2>/dev/null || true
grep -qx hit "$box/probe.log"
echo 'PASS: actual loopback HTTP status CGI responds on the configured panel port'
. "$ROOT/tests/updater-integration.sh"
