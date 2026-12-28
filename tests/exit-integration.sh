#!/bin/sh
# Offline country selection fixtures. All binaries, config and route sinks
# live in an isolated tree. No donor, GitHub or Cloudflare traffic.
set -eu
ROOT="$(CDPATH= cd -- "$(dirname "$0")/.." && pwd)"
box="$(mktemp -d "${TMPDIR:-/tmp}/fsr-exit.XXXXXX")"
trap 'rm -rf "$box"' 0
TEST_JQ="$(command -v jq)"
export TEST_JQ
. "$ROOT/tests/cgi-fixture.sh"
setup_cgi
case "$(uname -s)" in
  MSYS*|MINGW*)
    jq() { "$TEST_JQ" -b "$@"; }
    printf '\njq() { "$TEST_JQ" -b "$@"; }\n' >> "$FSR_LIB" ;;
esac
bearer="Bearer fixture-token"
export CONTENT_TYPE=application/json
mkdir -p "$FSR_USQUE_DIR" "$FSR_SHARE/bin"
cat > "$FSR_CONF" <<'CONF'
USQUE_IFACE="wpfixture"
USQUE_SNI="edge.example"
USQUE_ENDPOINT="162.159.199.1"
USQUE_PORT="8443"
USQUE_TRANSPORT="auto"
GOMEMLIMIT_MB="24"
CONF
echo '{"endpoint_v4":"162.159.198.1"}' > "$FSR_USQUE_DIR/config.json"
cat > "$FSR_USQUE_BIN" <<'STOCK'
#!/bin/sh
rm -f "$FSR_RUN/cli-active" "$FSR_RUN/awg-active"
echo ordinary >> "$FSR_RUN/launches"
STOCK
cat > "$FSR_SCRIPTS/routes-sync.sh" <<'ROUTES'
#!/bin/sh
[ -d "$FSR_RUN/update.lock" ] || exit 1
echo "$*" >> "$FSR_RUN/routes"
ROUTES
cat > "$FSR_SCRIPTS/opera-proxy.sh" <<'OPERA'
#!/bin/sh
fsr_opera_status() { echo '{"installed":true,"running":false}'; }
if [ "${0##*/}" = opera-proxy.sh ]; then
  case "$1" in
    fallback) [ -f "$FSR_RUN/usque-failopen" ] && echo auto >> "$FSR_RUN/opera-launch" ;;
    status) echo '{"tun_up":true,"running":true}' ;;
    *) exit 0 ;;
  esac
fi
OPERA
printf '#!/bin/sh\nexit 0\n' > "$FSR_SCRIPTS/smartdns-sync.sh"
chmod +x "$FSR_USQUE_BIN" "$FSR_SCRIPTS/"*.sh
cat >> "$FSR_LIB" <<'FIXTURE'
fsr_detect_arch() { echo arm64; }
fsr_restart_usque() {
  [ -d "$FSR_RUN/update.lock" ] || return 1
  echo "$$" > "$FSR_RUN/test-pid"
  (fsr_exec_usque)
}
fsr_warp_process_pid() { cat "$FSR_RUN/test-pid" 2>/dev/null; }
fsr_warp_cli_running() { [ -f "$FSR_RUN/cli-active" ]; }
fsr_awg_running() { [ -f "$FSR_RUN/awg-active" ]; }
fsr_warp_running() { [ -f "$FSR_RUN/test-pid" ]; }
fsr_warp_link_up() { [ -f "$FSR_RUN/test-pid" ]; }
fsr_route_active() { grep -q "^up $1$" "$FSR_RUN/routes"; }
fsr_warp_trace() { return 1; }
curl() {
  [ -d "$FSR_RUN/update.lock" ] || return 1
  case "$*" in *'--proto =https --proto-redir =https'*) ;; *) return 1 ;; esac
  dest=""
  while [ "$#" -gt 1 ]; do
    if [ "$1" = -o ]; then shift; dest="$1"; fi
    shift
  done
  case "$1" in
    https://www.vpngate.net/api/iphone/) cp "$FSR_RUN/gate.csv" "$dest" ;;
    https://api.github.com/repos/Dens777666555/fsr/releases/latest) cat "$FSR_RUN/release" ;;
    https://github.com/Dens777666555/fsr/releases/download/v0.6.0/warp-cli-linux-arm64) cp "$FSR_RUN/elf" "$dest" ;;
    https://github.com/Dens777666555/fsr/releases/download/v0.6.0/SHA256SUMS*) cp "$FSR_RUN/sums" "$dest" ;;
    *) return 1 ;;
  esac
}
FIXTURE

for action in set_transport warp_countries warp_exit_test warp_exit_apply warp_donor_delete warp_cli_install; do
  cgi GET "$action"; expect_failure 405
  bearer="" cgi POST "$action" '{}'; expect_failure 403
  mkdir "$FSR_RUN/update.lock"
  cgi POST "$action" '{}'; expect_failure 409
  rmdir "$FSR_RUN/update.lock"
  cgi POST "$action" '{}'; expect_failure 409
  jq -e '.code=="unmanaged"' "$box/json" >/dev/null
done
[ ! -e "$FSR_RUN/launches" ] && [ ! -e "$FSR_BIN/warp-cli" ]
echo 'Managed by FSR' > "$FSR_ETC/usque.owned"
echo 'PASS: method, CSRF, operation lock and adopted tunnel isolation'

awg='{"transport":"awg"}'
cgi POST set_transport "$awg"; expect_failure 409
jq -e '.code=="missing_cli"' "$box/json" >/dev/null
cgi POST set_transport '{"transport":"awg\n"}'; expect_failure 400
[ ! -f "$FSR_RUN/arm.state" ] && [ ! -f "$FSR_RUN/launches" ] || exit 1

asset=warp-cli-linux-arm64
{
  printf '\177ELF\002\001\001'
  dd if=/dev/zero bs=9 count=1 2>/dev/null
  printf '\002\000\267\000\001\000\000\000'
  dd if=/dev/zero bs=65512 count=1 2>/dev/null
} > "$FSR_RUN/elf"
url=https://github.com/Dens777666555/fsr/releases/download/v0.6.0
release() {
  printf '{"tag_name":"v0.6.0","assets":[{"name":"%s","state":"uploaded","size":65536,"browser_download_url":"%s/%s"},{"name":"%s","state":"uploaded","browser_download_url":"%s/%s"}]}\n' \
    "$asset" "$url" "$asset" "$1" "$url" "$1" > "$FSR_RUN/release"
}
sums() { sha256sum "$FSR_RUN/elf" | awk -v f="$asset" '{print $1 "  " f}' > "$FSR_RUN/sums"; }
release SHA256SUMS
printf '%064d  %s\n' 0 "$asset" > "$FSR_RUN/sums"
cgi POST warp_cli_install '{}'; expect_failure 422
jq -e '.code=="integrity_failed"' "$box/json" >/dev/null
cp "$FSR_RUN/elf" "$box/good"
printf '\050' | dd of="$FSR_RUN/elf" bs=1 seek=18 conv=notrunc 2>/dev/null
sums
cgi POST warp_cli_install '{}'; expect_failure 422
jq -e '.code=="invalid_binary"' "$box/json" >/dev/null
[ ! -e "$FSR_BIN/warp-cli" ]
cp "$box/good" "$FSR_RUN/elf"
sums
for list in SHA256SUMS SHA256SUMS-warp-cli; do
  release "$list"
  cgi POST warp_cli_install '{}'
  jq -e '.ok and .installed and .verified' "$box/json" >/dev/null
  # MSYS identifies executables by file magic. Check ELF permissions on Linux.
  case "$(uname -s)" in Linux) [ "$(stat -c %a "$FSR_BIN/warp-cli")" = 755 ] || exit 1 ;; esac
  cmp "$FSR_BIN/warp-cli" "$box/good"
  cgi POST warp_cli_install '{}'; expect_failure 409
  rm -f "$FSR_BIN/warp-cli"
done
[ ! -e "$FSR_RUN/arm.state" ]
echo 'PASS: optional install rejects false digest, wrong ELF and existing files, accepts both checksum manifests'

# Capture the preview budget without waiting for six slow connections.
cat > "$FSR_BIN/timeout" <<'TIMEOUT'
#!/bin/sh
export TEST_PREVIEW_LIMIT="$1"
shift
exec "$@"
TIMEOUT
chmod +x "$FSR_BIN/timeout"
echo 'PATH="$FSR_BIN:$PATH"' >> "$FSR_LIB"
cat > "$FSR_BIN/warp-cli" <<'CLI'
#!/bin/sh
set -eu
[ -d "$FSR_RUN/update.lock" ] && [ "$GOMEMLIMIT" = 24MiB ] || exit 1
case "$*" in *fixture-private*|*fixture-login*|*192.0.2.41*|*fixture-opaque*) exit 1 ;; esac
if [ "$1" = -awg ]; then
  [ "$#" = 9 ] && [ "$2" = -config ] && [ "$3" = "$FSR_ETC/usque/awg.json" ] &&
    [ "$4:$5" = -tun:wpfixture ] && [ "$6" = -status-file ] && [ "$7" = "$FSR_RUN/usque-loc" ] &&
    [ "$8" = -route-hook ] && [ "$9" = "$FSR_SHARE/scripts/warp-country.sh" ] || exit 1
  [ "$(awk '{print $3}' "$FSR_RUN/arm.state")" = awg ] || exit 1
  echo awg >> "$FSR_RUN/launches"
  touch "$FSR_RUN/awg-active"
  if [ -f "$FSR_RUN/fail-awg" ]; then
    echo failed > "$FSR_RUN/awg-failed"
    exit 0
  fi
  printf '%s wpfixture:0 FI HEL on\n' "$(date +%s)" > "$7"
  exit 0
fi
live=0; count=0; migrated=false; expect=""; loc=NL; route=""; budget=""
while [ "$#" -gt 0 ]; do
  case "$1" in
    -config) [ "$2" = "$FSR_ETC/usque/config.json" ] ;;
    -sni) sni="$2" ;;
    -endpoint) ip="$2" ;;
    -port) port="$2" ;;
    -transport) transport="$2" ;;
    -expect) expect="$2" ;;
    -ovpn-route) route="$2" ;;
    -ovpn)
      [ "${2##*/}" = "warp-gate-$count.ovpn" ] && [ -f "$2" ] && grep -q '^client' "$2" || exit 1
      grep -Fqx "# FSR-VPNGate 8.8.8.$((7-count))" "$2" || exit 1
      migrated=true; count=$((count+1)); loc=JP ;;
    -wg) grep -q '^PrivateKey = fixture-private' "$2"; migrated=true ;;
    -donor)
      [ "$2" = env ] && [ -z "${WARP_DONOR_PASS:-}" ] || exit 1
      grep -Fqx 'WARP_DONOR_ADDR=192.0.2.41:1080' "$WARP_DONOR_ENV_FILE"
      grep -Fqx 'WARP_DONOR_USER=fixture-login' "$WARP_DONOR_ENV_FILE"
      grep -Fqx 'WARP_DONOR_PASS=fixture-opaque=$x; !' "$WARP_DONOR_ENV_FILE"
      migrated=true ;;
    -tun) [ "$2" = wpfixture ]; live=1 ;;
    -status-file) status="$2" ;;
    -route-hook) [ "$2" = "$FSR_SHARE/scripts/warp-country.sh" ] ;;
    -timeout) budget="$2" ;;
    -check-donor)
      [ "$migrated" = true ] && [ "$live" = 0 ] && [ "$#" = 1 ] || exit 1
      [ ! -e "$FSR_RUN/reject-profile" ] || exit 1
      echo checked >> "$FSR_RUN/preflights"; exit 0 ;;
    *) exit 1 ;;
  esac
  shift 2
done
[ "$sni:$ip:$port" = edge.example:162.159.199.1:8443 ] || exit 1
[ "$migrated" = false ] || [ "$transport" = h3 ] || exit 1
[ "$count:$expect:$route" = '0::' ] || [ "$count:$expect:$route" = '6:JP:auto' ] || exit 1
if [ "$count:$live" = '6:0' ]; then
  echo "$TEST_PREVIEW_LIMIT" > "$FSR_RUN/preview-budget"
fi
case "$migrated:$budget" in true:20s|false:7s) ;; *) exit 1 ;; esac
if [ -f "$FSR_RUN/mismatch" ]; then loc=US; fi
if [ -f "$FSR_RUN/fail-launch" ]; then
  echo migration_failed > "$FSR_RUN/warp-exit-failed"
  exit 1
fi
if [ "$live" = 1 ]; then
  { [ -s "$FSR_RUN/arm.state" ] || [ -f "$FSR_RUN/test-rollback" ]; } && [ "$status" = "$FSR_RUN/usque-loc" ] || exit 1
  echo migrated >> "$FSR_RUN/launches"
  touch "$FSR_RUN/cli-active"
  printf '%s wpfixture:0 %s NRT plus\n' "$(date +%s)" "$loc" > "$status"
else
  printf 'transport=h3 migrated=%s loc=%s colo=NRT warp=plus\n' "$migrated" "$loc"
fi
CLI
chmod +x "$FSR_BIN/warp-cli"

clean_output() {
  if grep -Eq 'fixture-(private|login|opaque)|192\.0\.2\.41|warp-donor\.(env|wg)|Y2xpZW50Cg==' "$box/response" "$FSR_CONF" "$FSR_LOG" 2>/dev/null; then
    echo 'Unexpected private field' >&2
    exit 1
  fi
}
cp "$FSR_CONF" "$box/masque"
echo h2 > "$FSR_RUN/usque-mode"
touch "$FSR_RUN/fail-awg"
cgi POST set_transport "$awg"; expect_failure 502
jq -e '.code=="awg_reverted" and (has("arm_token")|not)' "$box/json" >/dev/null
cmp "$FSR_CONF" "$box/masque"
[ ! -f "$FSR_RUN/arm.state" ] && [ "$(tail -n 1 "$FSR_RUN/launches")" = ordinary ] || exit 1
grep -qx h2 "$FSR_RUN/usque-mode"
rm "$FSR_RUN/fail-awg"
cgi POST set_transport "$awg"
jq -e '.ok and .transport=="awg" and .armed' "$box/json" >/dev/null
cp "$box/json" "$box/trial"
# The browser remains reachable, but a cached trace for another ifindex
# must not disarm the 60-second rollback.
mv "$FSR_RUN/usque-loc" "$box/trace"
printf '%s wpfixture:999 NL AMS on\n' "$(date +%s)" > "$FSR_RUN/usque-loc"
cgi POST confirm_net "{\"token\":\"$(jq -r .arm_token "$box/trial")\"}"
jq -e '.ok==false and .confirmed==false' "$box/json" >/dev/null
mv "$box/trace" "$FSR_RUN/usque-loc"
cp "$box/trial" "$box/json"
confirm_change
cgi GET status
jq -e '.ok and .config.usque_transport=="awg" and .usque.transport=="awg" and .usque.loc=="FI" and
       (.usque.port==null) and .usque.active_sni=="" and (.warp_exit.active|not)' "$box/json" >/dev/null
for action in warp_probe set_warp_sni warp_exit_apply; do
  cgi POST "$action" '{}'; expect_failure 409
  jq -e '.code=="masque_only"' "$box/json" >/dev/null
done
grep -q '^up wpfixture$' "$FSR_RUN/routes"
cgi POST set_transport '{"transport":"auto"}'
confirm_change
[ "$(tail -n 1 "$FSR_RUN/launches")" = ordinary ] && [ ! -f "$FSR_RUN/awg-active" ] || exit 1
rm -f "$FSR_RUN/launches" "$FSR_RUN/routes" "$FSR_RUN/test-pid" "$FSR_RUN/usque-loc" "$FSR_RUN/usque-mode"
echo 'PASS: AWG needs a new PID, matching trace and routes, preserves H2 on failure and returns to MASQUE'
cgi POST warp_countries '{"refresh":false}'
jq -e '.ok and .countries==[]' "$box/json" >/dev/null
{
  echo '*vpn_servers'
  echo '#HostName,IP,Score,Ping,Speed,CountryLong,CountryShort,NumVpnSessions,Uptime,TotalUsers,TotalTraffic,LogType,Operator,Message,OpenVPN_ConfigData_Base64'
  for i in 1 2 3 4 5 6 7; do echo "a,8.8.8.$i,100,5,$i,Japan,JP,2,0,0,0,0,0,0,Y2xpZW50Cg=="; done
  echo '*'
} > "$FSR_RUN/gate.csv"
cgi POST warp_countries '{"refresh":true}'
jq -e '.ok and .countries==[{"cc":"JP","count":7}]' "$box/json" >/dev/null
clean_output
auto='{"mode":"auto","country":"","fallback":"usque"}'
jp='{"mode":"vpngate","country":"JP","fallback":"usque"}'
wg='{"mode":"wg","fallback":"usque","wg":"[Interface]\nPrivateKey = fixture-private\n[Peer]\n"}'
socks='{"mode":"socks5","fallback":"usque","socks":{"address":"192.0.2.41:1080","user":"fixture-login","password":"fixture-opaque=$x; !"}}'
for bad in '{"mode":"vpngate","country":"JP\n","fallback":"usque"}' \
  '{"mode":"socks5","fallback":"usque","socks":{"address":"1.2.3.4:1","user":"a"}}' \
  '{"mode":"socks5","fallback":"usque","socks":{"address":"1.2.3.4:1","password":"a\u0000b","user":"a"}}' \
  '{"mode":"wg","fallback":"usque","wg":"incomplete"}' \
  '{"mode":"auto","fallback":"usque","wg":"extra"}'; do
  cgi POST warp_exit_apply "$bad"; expect_failure 400
done
cgi POST warp_exit_apply '{"mode":"vpngate","country":"NL","fallback":"usque"}'; expect_failure 409
cgi POST warp_exit_apply '{"mode":"wg","fallback":"opera","wg":"[Interface]\nPrivateKey = fixture-private\n[Peer]\n"}'
expect_failure 409
cp "$FSR_CONF" "$box/original"
touch "$FSR_RUN/reject-profile"
cgi POST warp_exit_apply "$wg"; expect_failure 400
clean_output
rm "$FSR_RUN/reject-profile"
for request in "$auto" "$jp" "$wg" "$socks"; do
  cgi POST warp_exit_test "$request"
  jq -e '.ok and .colo=="NRT" and .warp=="plus"' "$box/json" >/dev/null
  clean_output
done
preview="$(cat "$FSR_RUN/preview-budget")"
cgi_limit="$(awk '{for (i=1;i<NF;i++) if ($i=="-t") print $(i+1)}' "$ROOT/etc/init.d/fsr.openwrt")"
[ "$preview" -ge $((6*20)) ] && [ "$cgi_limit" -gt $((preview+2*30)) ] || exit 1
touch "$FSR_RUN/mismatch"
cgi POST warp_exit_test "$jp"; expect_failure 502
jq -e '.code=="country_mismatch"' "$box/json" >/dev/null
rm "$FSR_RUN/mismatch"
cmp "$box/original" "$FSR_CONF"
for name in warp-donor.wg warp-donor.env; do [ ! -e "$FSR_ETC/$name" ]; done
[ ! -e "$FSR_RUN/arm.state" ] && [ ! -e "$FSR_RUN/launches" ]
[ -z "$(find "$FSR_RUN" -name 'exit.*' -o -name '*.ovpn')" ]
echo 'PASS: catalogue, four previews, overrides, mismatch, validation and no persistent changes'

cgi POST warp_exit_apply "$wg"
clean_output
jq -e '.ok and .loc=="NL" and .armed' "$box/json" >/dev/null
before="$(awk '{print $2}' "$FSR_RUN/arm.state")"
confirm_change
cgi POST warp_donor_delete '{"mode":"wg"}'; expect_failure 409
cgi POST warp_exit_apply "$socks"
[ "$(wc -l < "$FSR_RUN/preflights")" -eq 2 ]
clean_output
confirm_change
case "$(uname -s)" in
  Linux) for f in "$FSR_ETC/warp-donor.wg" "$FSR_ETC/warp-donor.env" "$FSR_RUN/vpngate-cache.json"; do
      [ "$(stat -c %a "$f")" = 600 ] || exit 1
    done ;;
esac
cgi POST warp_exit_test '{"mode":"socks5","fallback":"usque"}'
jq -e '.ok and .migrated' "$box/json" >/dev/null
cgi GET status
clean_output
jq -e '.ok and .warp_exit.active and .warp_exit.socks_saved and .warp_exit.wg_saved and
  .warp_exit.mode=="socks5" and .usque.transport=="h3" and .usque.loc=="NL"' "$box/json" >/dev/null
for scope in full fsr; do
  cgi POST diag_export "{\"scope\":\"$scope\"}"
  clean_output
done
cgi POST warp_exit_apply "$jp"
jq -e '.ok and .loc=="JP" and .colo=="NRT"' "$box/json" >/dev/null
saved="$(awk '{print $2}' "$FSR_RUN/arm.state")"
confirm_change
grep -q 'WARP_EXIT_COUNTRY="JP"' "$FSR_CONF"
cgi POST warp_donor_delete '{"mode":"wg"}'
jq -e '.ok' "$box/json" >/dev/null
[ ! -f "$FSR_ETC/warp-donor.wg" ]
cgi POST warp_exit_apply "$auto"
confirm_change
[ "$(tail -n 1 "$FSR_RUN/launches")" = ordinary ]
# Exercise restoration of a saved donor file and of a snapshot predating both.
touch "$FSR_RUN/test-rollback"
cgi POST rollback "{\"id\":\"$saved\"}"
jq -e '.ok' "$box/json" >/dev/null
rm -f "$FSR_RUN/test-rollback"
cmp "$FSR_ETC/warp-donor.wg" "$FSR_BACKUP/$saved/warp-donor.wg"
cgi POST rollback "{\"id\":\"$before\"}"
jq -e '.ok' "$box/json" >/dev/null
[ ! -e "$FSR_ETC/warp-donor.wg" ] && [ ! -e "$FSR_ETC/warp-donor.env" ]
cmp "$FSR_CONF" "$box/original"
echo 'PASS: managed PID transition, status, private files, deletion, armed apply and both rollback directions'

touch "$FSR_RUN/fail-launch"
cgi POST warp_exit_apply "$jp"; expect_failure 502
jq -e '.code=="migration_failed" and (has("arm_token")|not)' "$box/json" >/dev/null
[ -s "$FSR_RUN/arm.state" ] && [ "$(tail -n 1 "$FSR_RUN/launches")" = ordinary ] || exit 1
cgi GET status
jq -e '.warp_exit.reason=="migration_failed" and .warp_exit.active==false' "$box/json" >/dev/null
"$FSR_SCRIPTS/rollback-arm.sh" confirm "$(awk '{print $1}' "$FSR_RUN/arm.state")"
rm -f "$FSR_RUN/fail-launch" "$FSR_RUN/test-pid"
mkdir "$FSR_RUN/update.lock"
lines="$(wc -l < "$FSR_RUN/launches")"
"$FSR_SCRIPTS/usque-watchdog.sh" recover-exit
[ "$(wc -l < "$FSR_RUN/launches")" = "$lines" ]
rmdir "$FSR_RUN/update.lock"
"$FSR_SCRIPTS/usque-watchdog.sh" recover-exit
[ "$(wc -l < "$FSR_RUN/launches")" -gt "$lines" ]
[ ! -e "$FSR_RUN/opera-launch" ]
fsr_set_conf WARP_EXIT_FALLBACK opera && fsr_set_conf OPERA_AUTO_FALLBACK 1
"$FSR_SCRIPTS/usque-watchdog.sh" recover-exit
[ -s "$FSR_RUN/opera-launch" ] && grep -q '^up opera0$' "$FSR_RUN/routes" || exit 1
clean_output
echo 'PASS: migration failure keeps rollback armed, ordinary usque, watchdog lock and opt-in Opera recovery'
