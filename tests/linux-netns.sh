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
. "$ROOT/tests/dns-integration.sh"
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
# Real process RSS from the same lite status the dashboard polls.
check_rss() {
  jq -e --arg name "$1" --argjson pid "$2" '
    [.processes[] | select(.name==$name)] | length==1 and .[0].pid==$pid and
    (.[0] | if $pid==0 then .running==false and .rss_kb==0 and .rss_mb==0
      else .running and .rss_kb>0 and ((.rss_kb/1024-.rss_mb) as $d | $d > -0.051 and $d < 0.051) end)' "$box/json" >/dev/null
}

cgi GET status
jq -e '.system.platform=="openwrt" and .usque.loc=="NL" and .usque.colo=="AMS" and .opera.installed==false' "$box/json" >/dev/null
jq -e '.opera.last_reason=="" and .opera.log_tail==[]' "$box/json" >/dev/null
check_rss opera-proxy 0
check_rss hev-socks5-tunnel 0

# Check observed SNI through a real /proc command line and the shared launcher.
# The stand-in never opens a socket. Pending preferences must not change status.
[ "$FSR_USQUE_BIN" = "$box/share/bin/usque" ] && [ "$FSR_USQUE_DIR" = "$box/etc/usque" ] || exit 1
mkdir -p "$FSR_SHARE/bin" "$FSR_USQUE_DIR"
printf '#include <unistd.h>\nint main(void) { pause(); return 0; }\n' |
  cc -Wall -Wextra -Werror -x c - -o "$FSR_USQUE_BIN"
echo '{}' > "$FSR_USQUE_DIR/config.json"
echo 'Managed by FSR' > "$FSR_ETC/usque.owned"
fsr_warp_state usque-sni ya.ru
"$FSR_SCRIPTS/usque-openwrt.sh" &
warp_pid=$!
echo "$warp_pid" > "$FSR_RUN/usque.pid"
for delay in 1 2 3; do fsr_warp_running true && break; sleep 1; done
fsr_warp_running true
fsr_set_conf USQUE_SNI vk.com
cgi GET status
jq -e '.usque.managed and .usque.active_sni=="ya.ru" and .usque_sni=="vk.com"' "$box/json" >/dev/null
check_rss usque "$warp_pid"
fsr_stop_pid "$FSR_RUN/usque.pid" usque
wait "$warp_pid" 2>/dev/null || true
cgi GET status
jq -e '.usque.managed and .usque.active_sni=="" and .usque_sni=="vk.com"' "$box/json" >/dev/null
# The same managed PID file can refer to the foreground AWG client.
[ "$FSR_SBIN" = "$box/bin" ] || exit 1
cp "$FSR_USQUE_BIN" "$FSR_SBIN/warp-cli"
fsr_set_conf USQUE_TRANSPORT awg
"$FSR_SCRIPTS/usque-openwrt.sh" &
warp_pid=$!
echo "$warp_pid" > "$FSR_RUN/usque.pid"
for delay in 1 2 3; do fsr_awg_running && break; sleep 1; done
fsr_awg_running
fsr_cache_warp_trace usque0 "$(printf 'warp=on\nloc=NL\ncolo=AMS\n')"
cgi GET status
jq -e '.usque.transport=="awg"' "$box/json" >/dev/null
check_rss usque "$warp_pid"
fsr_stop_pid "$FSR_RUN/usque.pid" usque
wait "$warp_pid" 2>/dev/null || true
rm "$FSR_SBIN/warp-cli"
fsr_set_conf USQUE_TRANSPORT auto
fsr_set_conf USQUE_SNI ''
rm "$FSR_RUN/usque-sni" "$FSR_ETC/usque.owned" "$FSR_USQUE_DIR/config.json" "$FSR_USQUE_BIN"
echo 'PASS: observed SNI follows the live owned PID, not a pending configuration'
echo 'PASS: lite status reports VmRSS under usque for both MASQUE and warp-cli -awg'

# Even an otherwise valid line must not be read through a foreign symlink.
printf 'Init complete\n' > "$box/foreign.log"
ln -s "$box/foreign.log" "$FSR_RUN/opera-last.log"
cgi GET opera_status
jq -e '.opera.enabled==0 and .opera.region=="EU" and (.opera.running | not)
  and .opera.log_tail==[] and .opera.last_reason==""' "$box/json" >/dev/null
rm "$FSR_RUN/opera-last.log"
cgi GET opera_enable
expect_failure 405
cgi POST opera_enable '{"enable":1}'
expect_failure 403
jq -e 'has("opera")|not' "$box/json" >/dev/null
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
jq -e '.code=="port_busy" and .opera.last_reason=="port_busy" and (.opera.log_tail|length)>0' "$box/json" >/dev/null
kill -0 "$peer_pid"
kill "$peer_pid"
wait "$peer_pid" 2>/dev/null || true
[ ! -e "$FSR_RUN/arm.state" ]
# Failed starts must drain both streams before the error reaches the UI.
mkdir -p "$FSR_RUN/opera"
for failure in fail-early slow-selection; do
  touch "$FSR_RUN/opera/$failure"
  if [ "$failure" = slow-selection ]; then
    cgi POST opera_enable '{"enable":1,"region":"EU"}' &
    request_pid=$!
    for second in 1 2 3 4 5; do
      if grep -Fq 'Starting server selection' "$FSR_RUN/opera-last.log" 2>/dev/null; then break; fi
      sleep 1
    done
    [ -d "$FSR_RUN/update.lock" ] && [ -d "$FSR_RUN/opera.lock" ] || exit 1
    "$manager" status | jq -e '.last_reason=="" and (.log_tail | index("Starting server selection") != null)' >/dev/null
    wait "$request_pid"
    last_action=opera_enable
  else
    cgi POST opera_enable '{"enable":1,"region":"EU"}'
  fi
  rm "$FSR_RUN/opera/$failure"
  expect_failure 502
  reason=start_failed
  if [ "$failure" = slow-selection ]; then reason=endpoints_timeout; fi
  jq -e --arg why "$reason" '.code=="start_failed" and .opera.last_reason==$why
    and (.opera.running|not) and (.opera.log_tail|length)>0' "$box/json" >/dev/null
  [ ! -e "$FSR_RUN/arm.state" ] && [ ! -e "$FSR_RUN/opera-proxy.pid" ] || exit 1
  if grep -Fq private-fixture "$FSR_RUN/opera-last.log" "$box/json"; then exit 1; fi
done
cgi POST opera_enable '{"enable":1,"region":"EU"}'
jq -e '.opera.running and .opera.active_region=="EU" and .opera.last_reason==""' "$box/json" >/dev/null
[ "$(stat -c '%a' "$FSR_RUN/opera-last.log")" = 600 ]
grep -Fq 'Selected endpoint' "$FSR_RUN/opera-last.log"
grep -Fq 'Init complete' "$FSR_RUN/opera-last.log"
if grep -Fq private-fixture "$FSR_RUN/opera-last.log" "$box/json"; then exit 1; fi
confirm_change
old_pid="$(cat "$FSR_RUN/opera-proxy.pid")"
"$manager" apply
[ "$(cat "$FSR_RUN/opera-proxy.pid")" = "$old_pid" ]
# The failed region is still shown after the original EU listener recovers.
touch "$FSR_RUN/opera/reject-region"
cgi POST opera_region '{"region":"AM"}'
expect_failure 502
rm "$FSR_RUN/opera/reject-region"
for readback in error opera_status status; do
  if [ "$readback" != error ]; then cgi GET "$readback"; fi
  jq -e '.opera.running and .opera.active_region=="EU" and .opera.last_region=="AM"
    and .opera.last_reason=="region_unavailable" and (.opera.log_tail|length)>0
    and (.opera.log_tail|length)<=8' "$box/json" >/dev/null
  if grep -Fq private-fixture "$FSR_RUN/opera-last.log" "$box/json"; then exit 1; fi
done
[ ! -e "$FSR_RUN/arm.state" ]
cgi POST opera_region '{"region":"AS"}'
jq -e '.opera.running and .opera.active_region=="AS" and .opera.last_reason==""' "$box/json" >/dev/null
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

# Exercise the real manager and both firewall backends in this private
# namespace. The mock HEV owns its PID, the test supplies its kernel link.
"$routes" down
(
  box="$box/transparent"
  setup_cgi
  routes="$FSR_SCRIPTS/routes-sync.sh"
  manager="$FSR_SCRIPTS/opera-proxy.sh"
  watchdog="$FSR_SCRIPTS/usque-watchdog.sh"
  printf 'LAN_IFACE="br-lan"\nLAN_SUBNET="192.0.2.0/24"\nMOD_D2K="0"\n' > "$FSR_CONF"
  echo 198.51.100.0/24 > "$FSR_PRESETS/custom.list"
  echo 198.51.101.0/24 > "$FSR_PRESETS/youtube.list"
  echo 198.51.102.0/24 > "$FSR_PRESETS/iptv.list"
  echo 198.51.103.0/24 > "$FSR_PRESETS/telegram.list"
  echo 192.0.2.4 > "$FSR_PRESETS/exclude_clients.list"
  cat >> "$FSR_LIB" <<'OBSERVE'
fsr_warp_trace() {
  [ -f "$FSR_RUN/working" ] || return 1
  printf 'warp=on\nloc=NL\ncolo=AMS\n'
}
fsr_opera_egress_ok() {
  [ ! -f "$FSR_RUN/opera-stalled" ]
}
nslookup() {
  printf 'Name: %s\n' "$1"
  case "$1" in
    faceit.com) echo 'Address: 93.184.216.36' ;;
    api.faceit.com) echo 'Address: 93.184.216.37' ;;
    store.supercell.com)
      if [ -e "$FSR_RUN/dns-silent" ]; then return 1; fi
      if [ -e "$FSR_RUN/rotated" ]; then echo 'Address: 93.184.216.35'
      else printf 'Address: 93.184.216.34\nAddress: 127.0.0.1\n'; fi ;;
    *) printf 'Address: 172.16.0.3\n' ;;
  esac
}
timeout() {
  if [ "$2" = nslookup ]; then shift 2; nslookup "$@"; else command timeout "$@"; fi
}
curl() {
  target=""
  device=""
  while [ "$#" -gt 0 ]; do
    case "$1" in
      -o) shift; target="$1" ;;
      --interface) shift; device="$1" ;;
      -x) shift; [ "$1" = socks5h://127.0.0.1:18080 ] || return 1; device=opera0; touch "$FSR_RUN/proxy-probed" ;;
      https://store.supercell.com*) break ;;
    esac
    shift
  done
  [ "$#" -gt 0 ] && [ -n "$target" ] || return 1
  if [ "$device" = opera0 ]; then
    printf '200 0.1 12'
  else
    echo 'block access from your country' > "$target"
    printf '403 0.2 32'
  fi
}
fsr_restart_usque() { touch "$FSR_RUN/foreign-restart"; return 1; }
nft() {
  if [ "$1" = -f ] && [ -e "$FSR_RUN/reject-once" ]; then
    rm "$FSR_RUN/reject-once"
    return 1
  fi
  command nft "$@"
}
OBSERVE
  hev="$FSR_BIN/hev-socks5-tunnel"
  proxy="$FSR_BIN/opera-proxy"
  cc -Wall -Wextra -Werror -DWITH_SOCKS "$ROOT/tests/opera-listener.c" -o "$hev"
  cc -Wall -Wextra -Werror "$ROOT/tests/opera-listener.c" -o "$proxy"
  "$routes" up usque0
  if "$routes" up eth0; then exit 1; fi
  mkdir "$FSR_RUN/update.lock"
  if "$manager" start EU || "$routes" down || "$routes" up opera0; then exit 1; fi
  "$manager" status | jq -e '.running==false' >/dev/null
  grep -qx usque0 "$FSR_RUN/active-tunnel"
  rmdir "$FSR_RUN/update.lock"
  echo 'PASS: shared lock excludes direct Opera and route mutations'
  "$manager" start AM
  "$manager" status | jq -e '.tun_installed and .running and (.tun_up|not) and .mode=="local_proxy"' >/dev/null
  "$manager" stop
  cp "$hev" "$proxy"
  ip link add opera0 type dummy
  ip link set opera0 up
  if "$routes" up opera0; then exit 1; fi
  busybox sh "$manager" start AS
  "$manager" status | jq -e '.running and .mode=="local_proxy" and .last_reason=="tun_failed"' >/dev/null
  "$manager" stop
  ip link show opera0 >/dev/null
  ip link del opera0
  ip addr add 172.16.0.3/32 dev br-lan
  "$manager" start EU
  "$manager" status | jq -e '.running and .mode=="local_proxy" and .last_reason=="tun_failed"' >/dev/null
  ip addr show dev br-lan | grep -Fq 'inet 172.16.0.3/32'
  "$manager" stop
  ip addr del 172.16.0.3/32 dev br-lan
  # No link from HEV. Its SOCKS listener must be replaced with real HTTP.
  "$manager" start EU
  "$manager" status | jq -e '.running and .mode=="local_proxy" and (.tun_up|not) and .last_reason=="tun_failed"' >/dev/null
  [ ! -e "$FSR_RUN/opera-tun.pid" ]
  if tr '\000' '\n' < "/proc/$(cat "$FSR_RUN/opera-proxy.pid")/cmdline" | grep -q socks-mode; then exit 1; fi
  "$manager" stop

  # Same executable and valid start time but a different profile. Never kill it.
  "$hev" peer.yml &
  unrelated=$!
  sleep 1
  echo "$unrelated" > "$FSR_RUN/opera-tun.pid"
  printf '%s %s\n' "$(awk '{print $22}' "/proc/$unrelated/stat")" "$hev" > "$FSR_RUN/opera-tun.owner"
  "$manager" stop
  kill -0 "$unrelated"
  kill "$unrelated"
  wait "$unrelated" 2>/dev/null || true
  echo 'PASS: no SOCKS, foreign interface, unavailable TUN and reused HEV PID'

  mock_tun() {
    (
      n=0
      until [ -s "$FSR_RUN/opera-tun.pid" ]; do
        n=$((n + 1)); [ "$n" -lt 150 ] || exit 1
        sleep 0.1
      done
      ip link add opera0 type dummy
      ip addr add 172.16.0.3/32 dev opera0
      ip link set opera0 mtu 1280 up
    ) &
    mock_id=$!
  }
  check_route() {
    grep -qx "$1" "$FSR_RUN/active-tunnel"
    ip route show table 199 | grep -q "^default dev $1 .*metric 19900"
    ip rule show > "$box/policies"
    [ "$(grep -c '^1500:.*lookup 199$' "$box/policies")" = 3 ]
    grep -q '^1510:.*198.51.103.0/24 lookup 199$' "$box/policies"
    grep -q '^1490:.*192.0.2.4 lookup main$' "$box/policies"
  }
  check_tun() {
    wait "$mock_id"
    tun_pid="$(cat "$FSR_RUN/opera-tun.pid")"
    op_pid="$(cat "$FSR_RUN/opera-proxy.pid")"
    kill -0 "$tun_pid" && kill -0 "$op_pid" || exit 1
    tr '\000' '\n' < "/proc/$op_pid/cmdline" | grep -qx -- -socks-mode
    tr '\000' '\n' < "/proc/$tun_pid/cmdline" | grep -Fxq "$FSR_RUN/opera-tun.yml"
    printf 'tunnel:\n  name: opera0\n  mtu: 1280\n  ipv4: 172.16.0.3\nsocks5:\n  address: 127.0.0.1\n  port: 18080\n' |
      cmp - "$FSR_RUN/opera-tun.yml"
    check_route opera0
  }
  check_stopped() {
    [ ! -e "$FSR_RUN/opera-tun.pid" ] && [ ! -e "$FSR_RUN/opera-proxy.pid" ] &&
      [ ! -e "$FSR_RUN/opera-tun.yml" ] || exit 1
    for pid in "$tun_pid" "$op_pid"; do
      if [ -e "/proc/$pid/exe" ]; then exit 1; fi
    done
    ip link del opera0
    check_route usque0
  }

  # A failed firewall transaction must leave a previously working WARP
  # path selected and both newly started proxy children stopped.
  mock_tun
  touch "$FSR_RUN/reject-once"
  if "$manager" start EU; then exit 1; fi
  wait "$mock_id"
  [ ! -e "$FSR_RUN/reject-once" ] && [ ! -e "$FSR_RUN/opera-tun.pid" ] &&
    [ ! -e "$FSR_RUN/opera-proxy.pid" ] || exit 1
  ip link del opera0
  check_route usque0
  nft list table inet fsr_masque | grep -q 'oifname "usque0".*masquerade'
  echo 'PASS: conflicting HEV address and manual switch failure preserve WARP'

  # Manual mode must win over a recovered WARP and its delayed callbacks.
  mock_tun
  cgi POST opera_enable '{"enable":1,"region":"EU"}'
  jq -e '.ok and .opera.tun_up and .opera.mode=="transparent" and .opera.tun_iface=="opera0"' "$box/json" >/dev/null
  jq -e '.opera.last_reason=="" and (.opera.log_tail|length)>0' "$box/json" >/dev/null
  grep -Fq 'socks5 tunnel offload' "$FSR_RUN/opera-last.log"
  grep -Fq 'Init complete' "$FSR_RUN/opera-last.log"
  if grep -Fq private-fixture "$FSR_RUN/opera-last.log" "$box/json"; then exit 1; fi
  confirm_change
  check_tun
  cgi GET status
  jq -e '.active_tunnel=="opera0" and .opera.rules_count==4 and .usque.rules_count==0 and .usque.health!="ok"' "$box/json" >/dev/null
  check_rss opera-proxy "$op_pid"
  check_rss hev-socks5-tunnel "$tun_pid"
  jq -e '.routed=={youtube:1,iptv:1,telegram:1,custom:1} and .presets.excluded==1' "$box/json" >/dev/null
  ip rule del from 192.0.2.0/24 to 198.51.101.0/24 lookup 199 priority 1500
  cgi GET status
  jq -e '.active_tunnel=="opera0" and .presets.youtube==1 and .routed.youtube==0 and .routed.telegram==1' "$box/json" >/dev/null
  ip rule add from 192.0.2.0/24 to 198.51.101.0/24 lookup 199 priority 1500
  ip route del default dev opera0 metric 19900 table 199
  cgi GET status
  jq -e '.active_tunnel=="none" and .opera.tun_up and .usque.rules_count==0 and .routed.iptv==0' "$box/json" >/dev/null
  for action in up fw connect disconnect reconcile; do "$routes" "$action"; done
  "$routes" down usque0
  touch "$FSR_RUN/usque-failopen" "$FSR_RUN/working"
  "$watchdog"
  [ ! -e "$FSR_RUN/usque-failopen" ]
  [ "$tun_pid" = "$(cat "$FSR_RUN/opera-tun.pid")" ]
  check_route opera0
  nft list table inet fsr_masque > "$box/fw"
  grep -q 'oifname "opera0".*masquerade' "$box/fw"
  grep -q 'oifname "opera0".*maxseg size set 1240' "$box/fw"
  grep -q 'oifname "opera0".*fsr-masque-forward' "$box/fw"
  if grep -q usque0 "$box/fw"; then exit 1; fi
  cgi POST opera_enable '{"enable":0}'
  confirm_change
  check_stopped
  nft list table inet fsr_masque | grep -q 'oifname "usque0".*masquerade'
  echo 'PASS: manual Opera TUN, API, nftables and WARP callbacks'

  # Automatic failover while the external WARP process stays untouched.
  cgi POST opera_auto_fallback '{"enable":1,"region":"AS"}'
  jq -e '.ok and .opera.last_reason=="" and (.opera.log_tail|type)=="array"' "$box/json" >/dev/null
  confirm_change
  rm "$FSR_RUN/working"
  "$watchdog"
  check_route usque0
  mock_tun
  "$watchdog"
  check_tun
  "$watchdog"
  [ "$tun_pid" = "$(cat "$FSR_RUN/opera-tun.pid")" ]
  cgi GET status
  jq -e '.active_tunnel=="opera0" and .opera.fallback_active and .opera.active_region=="AS" and .usque.fail_open' "$box/json" >/dev/null
  check_rss opera-proxy "$op_pid"
  check_rss hev-socks5-tunnel "$tun_pid"
  touch "$FSR_RUN/working"
  "$watchdog"
  check_stopped
  cgi GET status
  jq -e '.active_tunnel=="usque0" and (.opera.running|not) and (.usque.fail_open|not)' "$box/json" >/dev/null
  check_rss opera-proxy 0
  check_rss hev-socks5-tunnel 0
  [ ! -e "$FSR_RUN/foreign-restart" ] && [ ! -e "$FSR_ETC/usque.owned" ] || exit 1
  "$routes" down
  echo 'PASS: real route switching on automatic Opera fallback and external WARP recovery'
  echo 'PASS: Opera and HEV VmRSS tracks managed PIDs, automatic fallback and shutdown'

  # Split egress. Exercise the kernel's LAN lookup, local SO_BINDTODEVICE
  # lookup, service source selection and exact ledger cleanup on both stacks.
  split_test() {
    token=fixture-token
    ip rule add from 192.0.2.50 to 203.0.113.1 lookup 198 priority 1495
    ip route add 77.111.244.0/22 dev wan-test metric 947
    touch "$FSR_RUN/opera/endpoint" "$FSR_RUN/working"
    rm -f "$FSR_RUN/opera/legacy"
    for body in '{"domains":[]}' '{"domains":["127.0.0.1"]}' '{"domains":["example.com\nother.test"]}' \
      '{"domains":["a..b"]}' '{"domains":["-z.test"]}' '{"domains":["a.test","b.test","c.test","d.test","e.test"]}'; do
      cgi POST opera_geo_add "$body"
      expect_failure 400
    done
    cgi POST opera_scope '{"scope":"broken"}'
    expect_failure 400
    for body in '{"content":"x.example/evil"}' '{"content":"10.0.0.1"}' '{"content":false}' '{"content":"evil\u0000.test"}'; do
      cgi POST presets "$(printf '%s' "$body" | jq -c '.name="geo_exit"')"
      expect_failure 400
    done
    token=wrong cgi POST presets '{"name":"geo_exit","content":""}'
    expect_failure 403
    token=wrong cgi POST opera_geo_add '{"domains":["store.supercell.com"]}'
    expect_failure 403
    mkdir "$FSR_RUN/update.lock"
    cgi POST opera_geo_add '{"domains":["store.supercell.com"]}'
    expect_failure 409
    rmdir "$FSR_RUN/update.lock"
    [ ! -e "$FSR_RUN/arm.state" ] && [ ! -e "$FSR_RUN/opera-proxy.pid" ]
    mock_tun
    cgi POST opera_geo_add '{"domains":["store.supercell.com","store.supercell.com"]}'
    jq -e '.ok and .armed and .opera.enabled==1 and .opera.active_region=="EU"
      and .opera.scope=="geo" and .opera.effective_scope=="geo" and .opera.via_warp
      and .opera.routes_ready and .opera.geo_count==1 and .opera.geo_routed==1' "$box/json" >/dev/null
    confirm_change
    wait "$mock_id"
    tun_pid="$(cat "$FSR_RUN/opera-tun.pid")"
    op_pid="$(cat "$FSR_RUN/opera-proxy.pid")"
    tr '\000' '\n' < "/proc/$op_pid/cmdline" | tail -n 2 | tr '\n' ' ' | grep -qx -- '-server-selection first '
    grep -qx store.supercell.com "$FSR_PRESETS/geo_exit.list"
    [ "$(grep -cx store.supercell.com "$FSR_PRESETS/geo_exit.list")" = 1 ]
    [ "$(stat -c '%a' "$FSR_RUN/opera-warp.applied")" = 600 ]
    cgi GET status
    jq -e '.active_tunnel=="usque0" and .opera.via_warp and .usque.rules_count==4 and .opera.geo_count==1
      and .config.opera_scope=="geo" and .config.opera_via_warp==1' "$box/json" >/dev/null
    if grep -Fq 45.60.12.34 "$box/json" "$FSR_RUN/opera-last.log"; then exit 1; fi
    check_route usque0
    for dest in 45.60.12.34 77.111.245.7 185.26.182.5; do
      ip -4 route get "$dest" | grep -q 'dev usque0 .*src 172.16.0.2'
    done
    ip route get 45.60.12.34 from 192.0.2.8 iif br-lan | grep -q 'dev wan-test'
    ip route get 93.184.216.34 from 192.0.2.8 iif br-lan | grep -q 'dev opera0'
    ip route get 93.184.216.34 from 192.0.2.4 iif br-lan | grep -q 'dev wan-test'
    ip route get 93.184.216.34 | grep -q 'dev wan-test'
    ip route get 93.184.216.34 oif opera0 | grep -q 'dev opera0'
    for dest in 198.51.101.7 198.51.102.9 198.51.103.3; do
      ip route get "$dest" from 192.0.2.8 iif br-lan | grep -q 'dev usque0'
    done
    ip rule show | grep -q '^1495:.*93.184.216.34 lookup 19[0-7]$'
    for action in fw sync reconcile; do "$routes" "$action"; done
    if [ "$TEST_PLATFORM" = openwrt ]; then
      [ "$(nft list table inet fsr_test_peer)" = "$peer" ]
      [ "$(nft list table inet fsr_masque | grep -c masquerade)" = 2 ]
    else
      for tun in usque0 opera0; do
        iptables -C FORWARD -i br-lan -o "$tun" -m comment --comment fsr-masque -j ACCEPT
        iptables -t nat -C POSTROUTING -o "$tun" -m comment --comment fsr-masque -j MASQUERADE
      done
    fi

    # A foreign trial listener is never reused, stopped or published as ours.
"$proxy" -bind-address 127.0.0.1:18081 -country EU -server-selection first >/dev/null 2>&1 &
foreign_trial=$!
sleep 1
kill -0 "$foreign_trial"
cgi POST opera_region '{"region":"AM"}'
expect_failure 409
jq -e '.code=="region_probe_busy" and .opera.tun_up and .opera.active_region=="EU"' "$box/json" >/dev/null
[ "$op_pid" = "$(cat "$FSR_RUN/opera-proxy.pid")" ]
[ "$tun_pid" = "$(cat "$FSR_RUN/opera-tun.pid")" ]
[ ! -e "$FSR_RUN/arm.state" ]
kill -0 "$foreign_trial"
kill "$foreign_trial"
wait "$foreign_trial" 2>/dev/null || true
echo 'PASS: foreign trial listener and both EU processes kept on port conflict'

# A failed SurfEasy discovery must not stop either active EU process.
    touch "$FSR_RUN/opera/reject-trial"
    cp "$FSR_CONF" "$box/eu.conf"
    cp "$FSR_RUN/opera-warp.applied" "$box/eu.service"
    cp "$FSR_RUN/routes.applied" "$box/eu.routes"
    for region in AM AS; do
      cgi POST opera_region "{\"region\":\"$region\"}"
      expect_failure 502
      jq -e --arg r "$region" '.code=="region_preserved" and .opera.last_region==$r
        and .opera.last_reason=="region_unavailable" and .opera.active_region=="EU"
        and .opera.mode=="transparent" and .opera.tun_up and .opera.via_warp' "$box/json" >/dev/null
      if grep -Fq private-fixture "$box/json"; then exit 1; fi
      [ ! -e "$FSR_RUN/arm.state" ] && [ ! -e "$FSR_RUN/opera.lock" ]
      cmp "$FSR_CONF" "$box/eu.conf"
      cmp "$FSR_RUN/routes.applied" "$box/eu.routes"
      cmp "$FSR_RUN/opera-warp.applied" "$box/eu.service"
      [ "$op_pid" = "$(cat "$FSR_RUN/opera-proxy.pid")" ]
      [ "$tun_pid" = "$(cat "$FSR_RUN/opera-tun.pid")" ]
      ip route get 93.184.216.34 from 192.0.2.8 iif br-lan | grep -q 'dev opera0'
    done
    rm "$FSR_RUN/opera/reject-trial"
    # Discovery succeeded but the final launch failed. Keep HEV and restore
    # the old SOCKS backend, never the legacy HTTP listener.
    touch "$FSR_RUN/opera/reject-region"
    cgi POST opera_region '{"region":"AS"}'
    rm "$FSR_RUN/opera/reject-region"
    expect_failure 502
    jq -e '.code=="region_preserved" and .opera.tun_up and .opera.active_region=="EU"' "$box/json" >/dev/null
    cmp "$FSR_CONF" "$box/eu.conf"
    for region in AM EU; do
      cgi POST opera_region "{\"region\":\"$region\"}"
      jq -e --arg r "$region" '.ok and .opera.tun_up and .opera.active_region==$r and .opera.last_reason==""' "$box/json" >/dev/null
      confirm_change
      [ "$tun_pid" = "$(cat "$FSR_RUN/opera-tun.pid")" ]
      if grep -q ':46A1 .* 0A ' /proc/net/tcp; then exit 1; fi
    done
    op_pid="$(cat "$FSR_RUN/opera-proxy.pid")"
    echo 'PASS: AM and AS failure preserves EU, late recovery and successful switching retain opera0'

    # The game button must verify live policy as well as stored labels.
    game='{"list":"custom","group":"CS2 / FACEIT","text":"faceit.com\napi.faceit.com","verify_warp":true}'
    cgi POST bulk_add '{"list":"custom","text":"127.0.0.1","verify_warp":true}'
    expect_failure 400
    cgi POST bulk_add "$game"
    jq -e '.ok and .added==2 and .warp_routed' "$box/json" >/dev/null
    confirm_change
    grep -Fqx '93.184.216.36 # CS2 / FACEIT (faceit.com)' "$FSR_PRESETS/custom.list"
    ip route get 93.184.216.37 from 192.0.2.8 iif br-lan | grep -q 'dev usque0'
    cgi POST probe_site '{"domain":"faceit.com"}'
    jq -e '.in_warp and .warp_routed' "$box/json" >/dev/null
    ip rule del from 192.0.2.0/24 to 93.184.216.36 lookup 199 priority 1500
    cgi POST probe_site '{"domain":"faceit.com"}'
    jq -e '.in_warp and (.warp_routed|not)' "$box/json" >/dev/null
    cgi POST bulk_add "$game"
    jq -e '.ok and .added==0 and .skipped==2 and .warp_routed' "$box/json" >/dev/null
    confirm_change
    cgi POST presets '{"name":"custom","content":"198.51.100.0/24"}'
    confirm_change
    check_route usque0
    echo 'PASS: verified game group, stale labels and duplicate-safe WARP repair'

    # DNS failures, repeated clicks, a 403 with a geographic body and a
    # successful Opera request must not change unrelated groups.
    cgi POST probe_site '{"domain":"store.supercell.com"}'
    jq -e '.ok and .in_geo and .geoblock and .opera_geoblock==false
      and any(.checks[]; .id=="opera" and .status=="ok" and .http_code=="200")' "$box/json" >/dev/null
    [ -f "$FSR_RUN/proxy-probed" ]
    cgi POST opera_geo_add '{"domains":["store.supercell.com","bad.example"]}'
    expect_failure 422
    if grep -q bad.example "$FSR_PRESETS/geo_exit.list"; then exit 1; fi
    cgi POST opera_geo_add '{"domains":["store.supercell.com"]}'
    confirm_change
    [ "$(grep -cx store.supercell.com "$FSR_PRESETS/geo_exit.list")" = 1 ]
    [ "$(ip rule show | grep -c '^1495:.*93.184.216.34')" = 1 ]
    [ "$(ip rule show | grep -c '^1485:.*to .*iif lo lookup')" = 3 ]
    cgi POST opera_scope '{"scope":"all"}'
    jq -e '.opera.effective_scope=="all" and .opera.via_warp' "$box/json" >/dev/null
    confirm_change
    check_route opera0
    ip route get 198.51.101.1 from 192.0.2.8 iif br-lan | grep -q 'dev opera0'
    ip route get 45.60.12.34 | grep -q 'dev usque0'
    cgi POST opera_scope '{"scope":"geo"}'
    confirm_change
    check_route usque0

    # Refresh after expiry with a missing DNS answer. The LAN rule and
    # private map must survive together; the next tick rotates the address.
    touch "$FSR_RUN/dns-silent"
    sed -i '1s/^[0-9]*/1/' "$FSR_RUN/geo-resolved"
    "$watchdog"
    grep -qx 'store.supercell.com 93.184.216.34' "$FSR_RUN/geo-resolved"
    [ "$(ip rule show | grep -c '^1495:.*93.184.216.34')" = 1 ]
    ip route get 93.184.216.34 from 192.0.2.8 iif br-lan | grep -q 'dev opera0'
    cgi GET opera_status
    jq -e '.opera.geo_dns_last_success>1' "$box/json" >/dev/null
    rm "$FSR_RUN/dns-silent"
    echo 'PASS: DNS outage preserves Opera cache and the real LAN rule'

    # Refresh through the normal tick as well as with WARP recovery disabled.
    # Expire just the cache timestamp, never wait a real minute in the suite.
    for enabled in 0 1; do
      if [ "$enabled" = 0 ]; then touch "$FSR_RUN/rotated"; old=34; new=35
      else rm "$FSR_RUN/rotated"; old=35; new=34; fi
      fsr_set_conf WARP_WATCHDOG "$enabled"
      sed -i '1s/^[0-9]*/1/' "$FSR_RUN/geo-resolved"
      "$watchdog"
      cgi GET status
      jq -e '.opera | has("geo_dns_last_success") and .geo_dns_last_success==null' "$box/json" >/dev/null
      ip route get "93.184.216.$new" from 192.0.2.8 iif br-lan | grep -q 'dev opera0'
      ip route get "93.184.216.$old" from 192.0.2.8 iif br-lan | grep -q 'dev wan-test'
      [ "$(cat "$FSR_RUN/opera-tun.pid")" = "$tun_pid" ]
      [ ! -e "$FSR_RUN/foreign-restart" ]
    done
    echo 'PASS: changing CDN IPs refresh through the minute tick without a WARP restart'

    # A deliberate removal through the existing editor must take effect immediately.
    cgi GET presets
    jq -e '.ok and (.lists.geo_exit|contains("store.supercell.com"))' "$box/json" >/dev/null
    cgi POST presets '{"name":"geo_exit","content":""}'
    confirm_change
    [ "$(stat -c '%a' "$FSR_PRESETS/geo_exit.list")" = 600 ]
    if ip rule show | grep -q '^1495:.*93.184.216.34'; then exit 1; fi
    ip route get 93.184.216.34 from 192.0.2.8 iif br-lan | grep -q 'dev wan-test'
    cgi POST presets '{"name":"geo_exit","content":"store.supercell.com\nbad.example"}'
    confirm_change
    cgi GET status
    jq -e '.opera.geo_count==2 and .opera.geo_routed==1' "$box/json" >/dev/null
    ln "$FSR_RUN/active-tunnel" "$box/before-retry"
    "$watchdog"
    [ "$(stat -c '%i' "$FSR_RUN/active-tunnel")" = "$(stat -c '%i' "$box/before-retry")" ]
    rm "$box/before-retry"
    # A genuinely missing policy for a resolved host still needs repair.
    geo_tab="$(awk '$1==1495 && $3=="93.184.216.34" {print $4}' "$FSR_RUN/routes.applied")"
    ip rule del from 192.0.2.0/24 to 93.184.216.34 lookup "$geo_tab" priority 1495
    "$watchdog"
    ip route get 93.184.216.34 from 192.0.2.8 iif br-lan | grep -q 'dev opera0'
    cgi POST presets '{"name":"geo_exit","content":"# example\nstore.supercell.com"}'
    confirm_change
    ip route get 93.184.216.34 from 192.0.2.8 iif br-lan | grep -q 'dev opera0'
    fsr_set_conf OPERA_VIA_WARP 0
    "$routes" sync
    [ ! -e "$FSR_RUN/opera-warp.applied" ]
    ip route get 45.60.12.34 | grep -q 'dev wan-test'
    ip route get 93.184.216.34 from 192.0.2.8 iif br-lan | grep -q 'dev opera0'
    fsr_set_conf OPERA_VIA_WARP 1
    "$routes" sync
    ip route get 45.60.12.34 | grep -q 'dev usque0 .*src 172.16.0.2'

    # A dead WARP with its link still up must not capture Opera itself.
    rm "$FSR_RUN/working"
    "$watchdog"
    "$watchdog"
    check_route opera0
    [ ! -e "$FSR_RUN/opera-auto" ] && [ ! -e "$FSR_RUN/opera-warp.applied" ]
    cgi GET status
    jq -e '.usque.fail_open and .opera.scope=="geo" and .opera.effective_scope=="all"
      and (.opera.via_warp|not)' "$box/json" >/dev/null
    cgi POST opera_geo_add '{"domains":["new.test"]}'
    expect_failure 409
    ip route get 45.60.12.34 | grep -q 'dev wan-test'
    touch "$FSR_RUN/working"
    "$watchdog"
    check_route usque0
    [ "$tun_pid" = "$(cat "$FSR_RUN/opera-tun.pid")" ] && [ "$op_pid" = "$(cat "$FSR_RUN/opera-proxy.pid")" ]
    [ ! -e "$FSR_RUN/foreign-restart" ]
    ip addr del 172.16.0.2/32 dev usque0
    ip addr add 172.16.0.8/32 dev usque0
    "$routes" connect
    ip route get 45.60.12.34 | grep -q 'dev usque0 .*src 172.16.0.8'
    ip addr del 172.16.0.8/32 dev usque0
    ip addr add 172.16.0.2/32 dev usque0
    "$routes" reconcile
    ip route get 45.60.12.34 | grep -q 'dev usque0 .*src 172.16.0.2'
    svc="$(awk 'NR==1 {print $4}' "$FSR_RUN/opera-warp.applied")"
    ip route add 45.60.12.34/32 dev wan-test table "$svc" metric 903
    # A peer reusing the table cannot divert unrelated router traffic.
    ip route add default dev br-lan table "$svc" metric 972
    ip route get 93.184.216.34 | grep -q 'dev wan-test'
    # Silent opera0 stall must enter Fail-Open on the 2nd tick (clearing 1495
    # and QUIC block while keeping usque0 alive) and restore routes once healthy.
    touch "$FSR_RUN/opera-stalled"
    "$watchdog"
    [ ! -e "$FSR_RUN/opera-failopen" ]
    ip rule show | grep -q '^1495:.*93.184.216.34 lookup 19[0-7]$'
    "$watchdog"
    [ -f "$FSR_RUN/opera-failopen" ]
    if ip rule show | grep -q '^1495:.*93.184.216.34'; then exit 1; fi
    if ip route get 93.184.216.34 from 192.0.2.8 iif br-lan | grep -q 'dev opera0'; then exit 1; fi
    rm "$FSR_RUN/opera-stalled"
    "$watchdog"
    [ ! -e "$FSR_RUN/opera-failopen" ] && [ ! -e "$FSR_RUN/opera-fails" ]
    ip rule show | grep -q '^1495:.*93.184.216.34 lookup 19[0-7]$'
    ip route get 93.184.216.34 from 192.0.2.8 iif br-lan | grep -q 'dev opera0'
    cgi POST opera_enable '{"enable":0}'
    confirm_change
    check_stopped
    [ ! -e "$FSR_RUN/opera-warp.applied" ] && [ ! -e "$FSR_RUN/opera-endpoint" ]
    if ip rule show | grep -Eq '^(1485|1489):|^1495:.*93.184.216.34'; then exit 1; fi
    ip rule show | grep -q '^1495:.*203.0.113.1 lookup 198$'
    ip route show table "$svc" | grep -q '^45.60.12.34 dev wan-test .*metric 903'
    if ip route show table "$svc" | grep -q usque0; then exit 1; fi
    ip route show | grep -q '77.111.244.0/22 dev wan-test .*metric 947'
    ip rule del from 192.0.2.50 to 203.0.113.1 lookup 198 priority 1495
    ip route del default dev br-lan table "$svc" metric 972
    ip route del 45.60.12.34/32 dev wan-test table "$svc" metric 903
    ip route del 77.111.244.0/22 dev wan-test metric 947
    echo "PASS: $TEST_PLATFORM geo isolation, live service sources, route recovery and peer-safe cleanup"
  }
  echo 1 > /proc/sys/net/ipv4/ip_forward
  ip link add wan-test type dummy
  ip link set wan-test up
  ip addr add 203.0.113.99/24 dev wan-test
  ip route add default dev wan-test metric 600
  ip addr add 172.16.0.2/32 dev usque0
  mkdir -p "$FSR_RUN/opera"
  split_test
  "$routes" down
  TEST_PLATFORM=keenetic_entware
  iptables -I FORWARD -i br-lan -o usque0 -m comment --comment peer-rule -j ACCEPT
  "$routes" up usque0
  split_test
  touch "$FSR_RUN/opera/legacy"
  fsr_set_conf OPERA_SCOPE all
  mock_tun
  "$manager" start AM
  check_tun
  iptables -C FORWARD -i br-lan -o opera0 -m comment --comment fsr-masque -j ACCEPT
  iptables -t nat -C POSTROUTING -o opera0 -m comment --comment fsr-masque -j MASQUERADE
  iptables -t mangle -C FORWARD -o opera0 -p tcp --tcp-flags SYN,RST SYN -j TCPMSS --set-mss 1240 -m comment --comment fsr-masque
  if iptables-save | grep 'fsr-masque' | grep -q usque0; then exit 1; fi
  "$manager" stop
  check_stopped
  iptables -t nat -C POSTROUTING -o usque0 -m comment --comment fsr-masque -j MASQUERADE
  if iptables-save | grep 'fsr-masque' | grep -q opera0; then exit 1; fi
  "$routes" down
  iptables -D FORWARD -i br-lan -o usque0 -m comment --comment peer-rule -j ACCEPT
  ip link del wan-test
  ip addr del 172.16.0.2/32 dev usque0
  echo 'PASS: Keenetic iptables FORWARD, NAT, TCPMSS and peer rule preservation'
)
"$routes" up usque0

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
