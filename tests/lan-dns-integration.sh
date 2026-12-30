#!/bin/sh
# Development only. Real SmartDNS, dnsmasq, UCI, iptables and nft in a
# disposable router namespace, with independent LAN and WAN namespaces.
set -eu
[ "$$" = 1 ] && [ "$(readlink /proc/self/ns/net)" != "${1:?parent network namespace required}" ] ||
  { echo 'Use the CI unshare command, never run on a router.' >&2; exit 1; }
ROOT="$(pwd)"
box="$(mktemp -d)"
finish() {
  rc=$?
  if [ "$rc" != 0 ]; then
    echo "Failed during: $step" >&2
    tail -n 12 "$box/log" "$box/system.log" /tmp/fsr-smartdns.log 2>/dev/null || :
    ss -lnutp 2>/dev/null | grep ':53' || :
  fi
  rm -rf "$box"
}
step=setup
trap finish 0
. "$ROOT/tests/cgi-fixture.sh"
setup_cgi
export FSR_LIB LAN_UCI="$3"
mkdir "$FSR_RUN/tools" "$FSR_RUN/uci" "$FSR_RUN/delta"
cp "$2" "$FSR_RUN/tools/smartdns"
cat >> "$FSR_LIB" <<'EOF'
export PATH="$FSR_RUN/tools:$PATH"
uci() { "$LAN_UCI" -c "$FSR_RUN/uci" -t "$FSR_RUN/delta" "$@"; }
EOF
. "$FSR_LIB"
sd="$FSR_SCRIPTS/smartdns-sync.sh"
wd="$FSR_SCRIPTS/usque-watchdog.sh"
backup="$FSR_ETC/dnsmasq.before-lan"
token=fixture-token
bearer='Bearer fixture-token'
export CONTENT_TYPE=application/json

ip link set lo up
make_peer() {
  unshare -n sleep 240 &
  peer=$!
  for retry in 1 2 3 4 5; do
    if [ "$(readlink "/proc/$peer/ns/net")" != "$(readlink /proc/self/ns/net)" ]; then break; fi
    sleep 1
  done
  [ "$(readlink "/proc/$peer/ns/net")" != "$(readlink /proc/self/ns/net)" ]
  ip link add "$1" type veth peer name peer0
  ip link set peer0 netns "$peer"
  ip addr add "$2.1/24" dev "$1"
  ip link set "$1" up
  nsenter -t "$peer" -n ip addr add "$2.2/24" dev peer0
  nsenter -t "$peer" -n ip link set peer0 up
  nsenter -t "$peer" -n ip route add default via "$2.1"
}
make_peer br0 198.18.4
lan=$peer
nsenter -t "$lan" -n ip addr add 198.18.4.3/24 dev peer0
make_peer wan0 198.18.5
wan=$peer

# All servers, including the normal upstream from the generated SmartDNS
# configuration, are inside this namespace. It has no Internet route.
for host in 1.1.1.1 9.9.9.9 77.88.8.8 203.0.113.53; do ip addr add "$host/32" dev lo; done
resolver() {
  dnsmasq --user=root --conf-file=/dev/null --no-hosts --no-resolv --bind-interfaces \
    --pid-file="$box/$1.pid" --listen-address="$2" --address="/example.com/$3"
}
resolver upstream 1.1.1.1,9.9.9.9,77.88.8.8 93.184.216.34
resolver other 203.0.113.53 93.184.216.20
# Simulate only the OpenWrt init-script bridge. Read the committed upstream
# from real UCI and run a real system resolver on 53. No host services.
cat > "$box/reload" <<'EOF'
#!/bin/sh
set -eu
. "$FSR_SHARE/scripts/lib.sh"
pidfile="$FSR_RUN/../system.pid"
if [ -s "$pidfile" ]; then
  pid="$(cat "$pidfile")"
  tr '\000' '\n' < "/proc/$pid/cmdline" | grep -Fxq -- "--pid-file=$pidfile"
  kill "$pid"
  for retry in 1 2 3; do [ -e "$pidfile" ] || break; sleep 1; done
  [ ! -e "$pidfile" ]
fi
if [ -f "$FSR_RUN/fail-reload" ]; then exit 1; fi
if [ "$(uci -q get 'dhcp.@dnsmasq[0].noresolv')" = 1 ]; then
  set -- "--server=$(uci -q get 'dhcp.@dnsmasq[0].server')"
else
  set -- --address=/example.com/93.184.216.10
fi
dnsmasq --user=root --conf-file=/dev/null --no-hosts --bind-interfaces --listen-address=198.18.4.1 \
  --no-resolv --pid-file="$pidfile" "$@"
echo reload >> "$FSR_RUN/reloads"
EOF
# In this copy there is no path to /etc/init.d/dnsmasq.
sed -i 's|cfg=/etc/config/dhcp|cfg="$FSR_RUN/uci/dhcp"|; s|/etc/init.d/dnsmasq reload|sh "$FSR_RUN/../reload" >> "$FSR_RUN/../system.log" 2>\&1|' "$FSR_SCRIPTS/dnsmasq.sh"
cat > "$FSR_RUN/uci/dhcp" <<'EOF'
config dnsmasq
  option noresolv '0'
  list server '8.8.8.8#53'
  list server '/example.net/2001:db8::1'
  option localservice '1'
config dnsmasq 'other'
  list server '9.9.9.9'
config dhcp 'lan'
  option start '100'
EOF
sh "$box/reload"
printf '%s\n' 198.18.4.3 > "$FSR_PRESETS/exclude_clients.list"
nft add table inet fw4
nft add chain inet fw4 sentinel
iptables -t nat -N UNRELATED

ask() {
  nsenter -t "$1" -n dig -r -b "$2" "@$3" -p "$4" +tries=1 +time=1 +short "$5" example.com. A
}
lan_query() { ask "$lan" "198.18.4.$1" "$2" 53 "$3"; }
active() {
  [ -f "$FSR_RUN/dns.active" ]
  for proto in +notcp +tcp; do
    [ "$(lan_query 2 203.0.113.53 "$proto")" = 93.184.216.34 ]
    [ "$(lan_query 3 203.0.113.53 "$proto")" = 93.184.216.20 ]
    [ "$(lan_query 2 198.18.4.1 "$proto")" = 93.184.216.34 ]
  done
  if [ "$TEST_PLATFORM" = openwrt ]; then
    [ "$(stat -c %a "$backup")" = 600 ]
    [ "$(uci get 'dhcp.@dnsmasq[0].server')" = '127.0.0.1#5354' ]
    [ "$(uci get 'dhcp.@dnsmasq[0].noresolv')" = 1 ]
    [ "$(lan_query 3 198.18.4.1 +notcp)" = 93.184.216.34 ]
    nft list table inet fsr_dns >/dev/null
  else
    iptables -t nat -S FSR_DNS >/dev/null
    [ "$(lan_query 3 198.18.4.1 +notcp)" = 93.184.216.10 ]
  fi
  cgi GET status
  jq -e '.ok and .config.smartdns_lan_active and .config.smartdns_socket=="owned"' "$box/json" >/dev/null
}
clear_dns() {
  [ ! -e "$FSR_RUN/dns.active" ] && [ ! -e "$FSR_RUN/dns.rules" ] && [ ! -e "$backup" ] || return 1
  if nft list table inet fsr_dns 2>/dev/null || iptables -t nat -S FSR_DNS 2>/dev/null; then return 1; fi
  iptables -t nat -S UNRELATED >/dev/null
  nft list chain inet fw4 sentinel >/dev/null
  [ "$(lan_query 2 198.18.4.1 +notcp)" = 93.184.216.10 ]
  [ "$(lan_query 2 203.0.113.53 +tcp)" = 93.184.216.20 ]
  [ "$(uci get 'dhcp.@dnsmasq[0].server')" = '8.8.8.8#53 /example.net/2001:db8::1' ]
  [ "$(uci get 'dhcp.@dnsmasq[0].noresolv')" = 0 ]
  [ "$(uci get dhcp.other.server)" = 9.9.9.9 ]
  cgi GET status
  jq -e '.ok and (.config.smartdns_lan_active==false)' "$box/json" >/dev/null
}

for TEST_PLATFORM in keenetic_entware openwrt; do
  dev=br0
  if [ "$TEST_PLATFORM" = openwrt ]; then
    dev=br-lan
    ip link set br0 down
    ip link set br0 name br-lan
    ip link set br-lan up
  fi
  step="$TEST_PLATFORM external and pre-existing objects"
  echo "Checking $step"
  printf 'LAN_IFACE="%s"\nMOD_D2K="0"\nMOD_SMARTDNS="1"\nSMARTDNS_MODE="external"\nSMARTDNS_AI_ENABLED="0"\nWARP_WATCHDOG="0"\n' "$dev" > "$FSR_CONF"
  "$sd" apply
  "$sd" watch
  clear_dns
  [ ! -e "$FSR_RUN/dns.watch" ]
  mkdir -p "$FSR_BACKUP/external"
  cp "$FSR_CONF" "$FSR_BACKUP/external/fsr.conf"
  fsr_set_conf SMARTDNS_MODE local
  if [ "$TEST_PLATFORM" = openwrt ]; then
    nft add table inet fsr_dns
    nft add chain inet fsr_dns sentinel
    if "$sd" apply 2>"$box/expected-conflict"; then exit 1; fi
    "$sd" stop
    nft list chain inet fsr_dns sentinel >/dev/null
    nft delete table inet fsr_dns
  else
    iptables -t nat -N FSR_DNS
    if "$sd" apply 2>"$box/expected-conflict"; then exit 1; fi
    "$sd" stop
    iptables -t nat -X FSR_DNS
  fi
  clear_dns
  # Start the actual 46.1 binary with the shipped encrypted upstreams.
  # This namespace is intentionally offline. The live lab tests DNS replies.
  step="$TEST_PLATFORM encrypted DNS configuration"
  fsr_set_conf SMARTDNS_DOH_ENABLED 1
  busybox sh "$sd" test-start
  fsr_pid_running "$FSR_RUN/smartdns.pid" smartdns
  grep -Fxq 'server-https https://dns.adguard-dns.com/dns-query' "$FSR_ETC/smartdns.conf"
  grep -Fxq 'server-tls common.dot.dns.yandex.net:853' "$FSR_ETC/smartdns.conf"
  "$sd" stop
  fsr_set_conf SMARTDNS_DOH_ENABLED 0
  clear_dns
  echo "PASS: $TEST_PLATFORM SmartDNS 46.1 starts with Cloudflare and AdGuard DoH plus Yandex DoT"

  step="$TEST_PLATFORM installer handoff, real UDP and TCP"
  echo "Checking $step"
  # The installer tests ownership before persisting local mode. Hand over
  # the same PID to the watchdog without a restart under its existing lock.
  fsr_update_lock
  fsr_set_conf SMARTDNS_MODE standby
  fsr_set_conf MOD_SMARTDNS 0
  busybox sh "$sd" test-start
  fsr_pid_running "$FSR_RUN/smartdns.pid" smartdns
  starter=$_fsr_pid
  [ ! -e "$FSR_RUN/dns.watch" ] && [ ! -e "$FSR_RUN/dns.rules" ] || exit 1
  fsr_set_conf SMARTDNS_MODE local
  fsr_set_conf MOD_SMARTDNS 1
  busybox sh "$sd" reconcile
  [ "$(cat "$FSR_RUN/smartdns.pid")" = "$starter" ]
  [ -s "$FSR_RUN/dns.watch" ]
  fsr_update_unlock
  active
  echo "PASS: $TEST_PLATFORM BusyBox installer handoff, ownership and A reply"
  step="$TEST_PLATFORM DNS flock contention"
  (
    exec 9>>"$FSR_RUN/dns.flock"
    flock -n 9
    # Drop the inherited descriptor. A concurrent sync must fail before
    # restarting the resolver, even if the owner directory is still absent.
    if busybox sh "$sd" apply 9>&-; then exit 1; fi
    [ ! -e "$FSR_RUN/dns.lock" ]
    [ "$(cat "$FSR_RUN/smartdns.pid")" = "$starter" ]
  )
  active
  echo "PASS: $step"
  for proto in +notcp +tcp; do
    [ "$(ask "$wan" 198.18.5.2 203.0.113.53 53 "$proto")" = 93.184.216.20 ]
    for host in 198.18.5.1 198.18.4.1; do
      if ask "$wan" 198.18.5.2 "$host" 5354 "$proto" >/dev/null 2>&1; then exit 1; fi
    done
  done
  echo "PASS: $TEST_PLATFORM real DNS, exclusions, WAN isolation and foreign rules"
  step="$TEST_PLATFORM firewall reload"
  if [ "$TEST_PLATFORM" = openwrt ]; then
    saved="$(sha256sum "$backup" "$FSR_RUN/reloads")"
    nft delete table inet fsr_dns
  else
    iptables -t nat -F PREROUTING
    iptables -t nat -F FSR_DNS
    iptables -t nat -X FSR_DNS
  fi
  "$FSR_SCRIPTS/routes-sync.sh" fw
  "$sd" watch
  active
  if [ "$TEST_PLATFORM" = openwrt ]; then
    [ "$saved" = "$(sha256sum "$backup" "$FSR_RUN/reloads")" ]
  else
    [ "$(iptables -t nat -S PREROUTING | grep -c ' -j FSR_DNS')" = 2 ]
  fi

  # A stalled resolver cannot hold client DNS, even during a long update.
  step="$TEST_PLATFORM DNS silence, update lock and recovery"
  fsr_pid_running "$FSR_RUN/smartdns.pid" smartdns
  owner=$_fsr_pid
  mkdir "$FSR_RUN/update.lock"
  kill -STOP "$owner"
  "$wd"
  clear_dns
  fsr_owns_smartdns "$owner"
  kill -CONT "$owner"
  "$sd" watch
  clear_dns
  rmdir "$FSR_RUN/update.lock"
  "$wd"
  active
  echo "PASS: $TEST_PLATFORM silent socket bypassed while locked and restored after A reply"

  # Upstream loss must trigger Fail-Open even though serve-expired is enabled
  # and example.com was just resolved.
  step="$TEST_PLATFORM upstream loss bypasses serve-expired cache"
  up_pid="$(cat "$box/upstream.pid")"
  kill -STOP "$up_pid"
  "$wd"
  clear_dns
  kill -CONT "$up_pid"
  "$wd"
  active
  echo "PASS: $TEST_PLATFORM upstream loss triggers Fail-Open without stale cache false positive"

  # A dead holder leaving dns.lock must not block emergency Fail-Open.
  step="$TEST_PLATFORM stale dns.lock recovery during Fail-Open"
  mkdir "$FSR_RUN/dns.lock"
  : > "$FSR_RUN/dns.lock/owner.999999"
  fsr_pid_running "$FSR_RUN/smartdns.pid" smartdns
  owner=$_fsr_pid
  kill -STOP "$owner"
  "$wd"
  clear_dns
  [ ! -e "$FSR_RUN/dns.lock" ]
  kill -CONT "$owner"
  "$wd"
  active
  echo "PASS: $TEST_PLATFORM stale dns.lock reclaimed during Fail-Open"

  step="$TEST_PLATFORM process loss with WARP watchdog disabled"
  fsr_pid_running "$FSR_RUN/smartdns.pid" smartdns
  kill -KILL "$_fsr_pid"
  "$wd" loop &
  watcher=$!
  for retry in 1 2 3 4 5 6 7 8; do
    [ -e "$FSR_RUN/dns.active" ] || break
    sleep 1
  done
  # Wait for the withdrawal including the init-script reload to finish.
  for retry in 1 2 3 4; do
    [ -d "$FSR_RUN/dns.lock" ] || break
    sleep 1
  done
  clear_dns
  for retry in 1 2 3 4 5 6 7 8 9 10; do
    [ ! -e "$FSR_RUN/dns.active" ] || break
    sleep 1
  done
  active
  kill "$watcher"
  wait "$watcher" 2>/dev/null || :
  echo "PASS: $TEST_PLATFORM background withdrawal and automatic restart"
  step="$TEST_PLATFORM disable, system DNS and rollback"
  # An external config edit must release the redirect even when the
  # service manager is not called explicitly and an update is in progress.
  fsr_set_conf MOD_SMARTDNS 0
  mkdir "$FSR_RUN/update.lock"
  "$sd" watch
  clear_dns
  rmdir "$FSR_RUN/update.lock"
  "$sd" watch
  [ ! -e "$FSR_RUN/smartdns.pid" ]
  clear_dns
  [ ! -e "$FSR_RUN/dns.watch" ]
  for mode in 1 0 1; do
    cgi POST toggle "{\"module\":\"smartdns\",\"enable\":$mode}"
    confirm_change
    if [ "$mode" = 1 ]; then active; else clear_dns; fi
  done
  cgi POST smartdns '{"mode":"system"}'
  confirm_change
  clear_dns
  cgi POST smartdns '{"mode":"local"}'
  confirm_change
  active
  "$FSR_SCRIPTS/rollback.sh" external
  clear_dns
  [ ! -e "$FSR_RUN/dns.watch" ]
  echo "PASS: $TEST_PLATFORM disable, confirmed CGI settings and rollback to external"

  step="$TEST_PLATFORM foreign rules added after activation"
  fsr_set_conf SMARTDNS_MODE local
  "$sd" apply
  if [ "$TEST_PLATFORM" = openwrt ]; then
    nft add rule inet fsr_dns lan_dns ip saddr 198.18.4.10 return
  else
    iptables -t nat -A FSR_DNS -s 198.18.4.10 -j RETURN
  fi
  fsr_pid_running "$FSR_RUN/smartdns.pid" smartdns
  kill -STOP "$_fsr_pid"
  "$sd" watch
  fsr_owns_smartdns "$_fsr_pid"
  kill -CONT "$_fsr_pid"
  "$sd" stop
  if [ "$TEST_PLATFORM" = openwrt ]; then
    remainder="$(nft -n list table inet fsr_dns)"
    nft delete table inet fsr_dns
  else
    remainder="$(iptables -t nat -S FSR_DNS)"
    iptables -t nat -D FSR_DNS -s 198.18.4.10 -j RETURN
    iptables -t nat -X FSR_DNS
  fi
  case "$remainder" in *fsr-dns-*|*REDIRECT*|*redirect*) exit 1 ;; *198.18.4.10*) ;; *) exit 1 ;; esac
  clear_dns
  echo "PASS: $TEST_PLATFORM emergency removal preserves an appended foreign rule"
done

step="OpenWrt UCI edge cases"
. "$FSR_SCRIPTS/dnsmasq.sh"
SD_PORT=5354
uci set dhcp.lan.start=150
if dnsmasq_sync up; then exit 1; fi
[ ! -e "$backup" ]
[ "$(uci get dhcp.lan.start)" = 150 ]
uci revert dhcp
dnsmasq_sync up
# Pending changes created after activation must neither delay DNS recovery
# nor be committed, reverted, or lost with the old upstream.
uci set dhcp.lan.start=151
dnsmasq_sync down
[ "$(uci get dhcp.lan.start)" = 151 ]
[ "$(uci get 'dhcp.@dnsmasq[0].noresolv')" = 0 ]
uci revert dhcp
[ "$(uci get dhcp.lan.start)" = 100 ]
clear_dns
dnsmasq_sync up
uci add_list 'dhcp.@dnsmasq[0].server=8.8.4.4'
uci set dhcp.lan.start=125
uci commit dhcp
dnsmasq_sync down
[ "$(uci get 'dhcp.@dnsmasq[0].server')" = '8.8.8.8#53 /example.net/2001:db8::1 8.8.4.4' ]
[ "$(uci get dhcp.lan.start)" = 125 ]
uci delete 'dhcp.@dnsmasq[0].server'
uci delete 'dhcp.@dnsmasq[0].noresolv'
uci commit dhcp
dnsmasq_sync up
touch "$FSR_RUN/fail-reload"
if dnsmasq_sync down; then exit 1; fi
[ -s "$backup" ]
rm -f "$FSR_RUN/fail-reload"
dnsmasq_sync down
[ ! -e "$backup" ]
if uci -q get 'dhcp.@dnsmasq[0].server' || uci -q get 'dhcp.@dnsmasq[0].noresolv'; then exit 1; fi
echo "PASS: OpenWrt pending edits, appended upstream, missing keys, reload retry"
