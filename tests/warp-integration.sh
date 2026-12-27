#!/bin/sh
# Offline fixtures only. The CI runner also exercises the real loopback proxy
# manager in a private Linux network + PID namespace.
set -eu
ROOT="$(CDPATH= cd -- "$(dirname "$0")/.." && pwd)"
box="$(mktemp -d "${TMPDIR:-/tmp}/fsr-warp.XXXXXX")"
trap 'rm -rf "$box"' 0
TEST_JQ="$(command -v jq)"
export TEST_JQ
. "$ROOT/tests/cgi-fixture.sh"
setup_cgi
origin=http://router
token=""
bearer="Bearer fixture-token"
export CONTENT_TYPE=application/json
case "$(uname -s)" in
  MSYS*|MINGW*)
    jq() { "$TEST_JQ" -b "$@"; }
    printf '\njq() { "$TEST_JQ" -b "$@"; }\n' >> "$FSR_LIB" ;;
esac
mkdir -p "$FSR_USQUE_DIR" "$FSR_SHARE/bin"
printf 'USQUE_IFACE="wpfixture"\nUSQUE_TRANSPORT="auto"\nUSQUE_SNI="consumer-masque.cloudflareclient.com"\n' > "$FSR_CONF"
echo '{"endpoint_v4":"162.159.198.1","private_key":"fixture-only"}' > "$FSR_USQUE_DIR/config.json"
cp "$FSR_USQUE_DIR/config.json" "$box/orig.json"
printf '#!/bin/sh\nprintf "%%s\\n" "$@" > "$FSR_RUN/tunnel.args"\n' > "$FSR_USQUE_BIN"
cat > "$FSR_RUN/init" <<'INIT'
#!/bin/sh
[ "$1" = restart_tunnel ] && [ -d "$FSR_RUN/update.lock" ] || exit 1
echo restart >> "$FSR_RUN/restarts"
[ ! -e "$FSR_RUN/bad-restart" ]
INIT
chmod 755 "$FSR_USQUE_BIN" "$FSR_RUN/init"
cat >> "$FSR_LIB" <<'STUBS'
FSR_INIT="$FSR_RUN/init"
fsr_detect_arch() { cat "$FSR_RUN/arch"; }
opkg() {
  [ -d "$FSR_RUN/update.lock" ] && [ "$*" = 'install hev-socks5-tunnel' ] || return 1
  echo "$*" >> "$FSR_RUN/opkg-log"
  [ -f "$FSR_RUN/hev-available" ] || return 1
  printf '#!/bin/sh\nexit 1\n' > "$FSR_BIN/hev-socks5-tunnel"
  chmod 755 "$FSR_BIN/hev-socks5-tunnel"
}
fsr_warp_running() { [ "$1" = true ] && [ -f "$FSR_RUN/process" ]; }
fsr_warp_trace() {
  [ -f "$FSR_RUN/healthy" ] || return 1
  printf 'warp=on\nloc=NL\ncolo=AMS\n'
}
pidof() { return 1; }
nft() { return 1; }
ip() {
  case "$*" in
    'link show wpfixture') [ -e "$FSR_RUN/link" ] && echo '7: wpfixture: <POINTOPOINT,UP,LOWER_UP> state UNKNOWN' ;;
    'link show opera0') [ -e "$FSR_RUN/has-tun" ] && echo '8: opera0: <POINTOPOINT,UP> state UNKNOWN' ;;
    'route show table 199') cat "$FSR_RUN/current-route" ;;
    'rule show') cat "$FSR_RUN/rules" ;;
    *) return 1 ;;
  esac
}
curl() {
  case "$*" in
    '-q --version') echo 'Features: HTTP2 HTTP3'; return ;;
    *--resolve*)
      [ -d "$FSR_RUN/update.lock" ] || return 1
      [ ! -e "$FSR_RUN/offline" ] || return 1
      case "$*" in
        *8443:162.159.197.2*--http3-only*) echo "$*" > "$FSR_RUN/probe.args"; echo '3 0.012' ;;
        *4500:162.159.199.1*--http3-only*) echo '3 0.024' ;;
        *443:162.159.199.2*--http2*) echo '2 0.052' ;;
        *443:162.159.198.2*--http2*) echo '2 0.300' ;;
        *443:162.159.197.1*--http3-only*) echo '1.1 0.001' ;; # wrong protocol
        *) return 1 ;;
      esac
      return ;;
    *generate_204*) return 1 ;;
  esac
  case "$*" in *'--proto =https --proto-redir =https'*) ;; *) return 1 ;; esac
  [ -d "$FSR_RUN/update.lock" ] || return 1
  dest=""
  while [ "$#" -gt 1 ]; do
    if [ "$1" = -o ]; then shift; dest="$1"; fi
    shift
  done
  case "$1" in
    https://api.github.com/repos/Alexey71/opera-proxy/releases/latest) cat "$FSR_RUN/release" ;;
    https://github.com/Alexey71/opera-proxy/releases/download/v1.33.0/opera-proxy.linux-*) cp "$FSR_RUN/elf" "$dest" ;;
    https://github.com/Alexey71/opera-proxy/releases/download/v1.33.0/SHA256SUMS) cp "$FSR_RUN/sums" "$dest" ;;
    *) return 1 ;;
  esac
}
STUBS
echo arm64 > "$FSR_RUN/arch"
for action in set_warp_sni warp_probe warp_apply warp_migrate_test opera_install opera_auto_fallback; do
  cgi GET "$action"
  expect_failure 405
  bearer="" cgi POST "$action" '{}'
  expect_failure 403
  mkdir "$FSR_RUN/update.lock"
  cgi POST "$action" '{}'
  expect_failure 409
  [ -d "$FSR_RUN/update.lock" ]
  rmdir "$FSR_RUN/update.lock"
done
cgi POST warp_probe
expect_failure 409
jq -e '.code=="unmanaged"' "$box/json" >/dev/null
cgi POST warp_apply '{}'
expect_failure 409
cgi POST set_warp_sni '{"sni":"vk.com"}'
expect_failure 409
jq -e '.code=="unmanaged"' "$box/json" >/dev/null
[ ! -e "$FSR_RUN/restarts" ] && [ ! -e "$FSR_RUN/arm.state" ] || exit 1
echo 'Managed by FSR' > "$FSR_ETC/usque.owned"
echo 'PASS: method, CSRF, shared lock and external tunnel guards'

touch "$FSR_RUN/process" "$FSR_RUN/link" "$FSR_RUN/healthy"
printf '1500: from 192.0.2.0/24 to 198.51.100.0/24 lookup 199\n' > "$FSR_RUN/rules"
echo 'default dev wpfixture scope link metric 19900' > "$FSR_RUN/current-route"
printf 'default wpfixture 19900 199\n1500 192.0.2.0/24 198.51.100.0/24 199\n' > "$FSR_RUN/routes.applied"
health() {
  cgi GET status
  jq -e --arg h "$1" '.ok and .usque.health==$h' "$box/json" >/dev/null
}
health ok
jq -e '.active_tunnel=="usque0" and .usque.rules_count==1 and .usque.rx_bytes==0 and .usque.loc=="NL"' "$box/json" >/dev/null
echo 'default dev wpfixture metric 202' > "$FSR_RUN/current-route"
health degraded
jq -e '.active_tunnel=="none"' "$box/json" >/dev/null
echo 'default dev wpfixture scope link metric 19900' > "$FSR_RUN/current-route"
echo "1 $(date +%s)" > "$FSR_RUN/usque-fails"
health degraded
echo "1 1" > "$FSR_RUN/usque-fails"
health ok
rm "$FSR_RUN/usque-fails"
touch "$FSR_RUN/usque-failopen"
health degraded
rm "$FSR_RUN/usque-failopen"
echo '1500: from all lookup 1990' > "$FSR_RUN/rules"
health degraded
rm "$FSR_RUN/process"
health down
touch "$FSR_RUN/process"
rm "$FSR_RUN/link"
health down
touch "$FSR_RUN/link"
echo 'PASS: status health, trace evidence, stale failures and exact table matching'

# Only confirm_net can authenticate via JSON, and the change token still matters.
echo 'change-1 initial' > "$FSR_RUN/arm.state"
cgi GET 'status&confirm_probe=1'
jq -e '.ok and .rollback_armed and .csrf_token=="fixture-token"' "$box/json" >/dev/null
bearer=""
beacon='{"token":"change-1","beacon":true,"csrf_token":"fixture-token"}'
cgi POST warp_probe "$beacon"
expect_failure 403
origin=http://elsewhere cgi POST confirm_net "$beacon"
expect_failure 403
CONTENT_TYPE=text/plain cgi POST confirm_net "$beacon"
expect_failure 403
cgi POST confirm_net '{"token":"change-1","beacon":true,"csrf_token":"wrong"}'
expect_failure 403
cgi POST confirm_net '{"token":"change-1","csrf_token":"fixture-token"}'
expect_failure 403
cgi POST confirm_net '{"token":"change-1!","beacon":true,"csrf_token":"fixture-token"}'
jq -e '.confirmed==false' "$box/json" >/dev/null
[ -e "$FSR_RUN/arm.state" ]
mkdir "$FSR_RUN/update.lock"
cgi POST confirm_net "$beacon"
jq -e '.ok and .confirmed' "$box/json" >/dev/null
rmdir "$FSR_RUN/update.lock"
[ ! -e "$FSR_RUN/arm.state" ]
cgi POST confirm_net "$beacon"
jq -e '.confirmed==false' "$box/json" >/dev/null
bearer="Bearer fixture-token"
echo 'PASS: beacon requires matching origin, JSON, CSRF and a current single-use token'

touch "$FSR_RUN/offline"
cgi POST warp_probe
jq -e '.ok and .best==null and (.nodes|length)==54' "$box/json" >/dev/null
rm "$FSR_RUN/offline"
cgi POST warp_probe
jq -e '.ok and (.nodes|unique_by([.endpoint,.port])|length)==54 and .best.endpoint=="162.159.197.2"
  and .best.port==8443 and .best.transport=="h3" and .best.latency_ms==12
  and any(.nodes[]; .endpoint=="162.159.199.1" and .port==4500 and .h3_ms==24)
  and any(.nodes[]; .endpoint=="162.159.199.2" and .port==443 and .h2_ms==52)' "$box/json" >/dev/null
best="$(jq -c '.best' "$box/json")"
cgi POST warp_apply '{"endpoint":"127.0.0.1","port":443,"transport":"h2"}'
expect_failure 409
cp "$FSR_RUN/warp-probe.json" "$box/fresh"
jq '.ts=1' "$box/fresh" > "$FSR_RUN/warp-probe.json"
cgi POST warp_apply "$best"
expect_failure 409
cp "$box/fresh" "$FSR_RUN/warp-probe.json"
cgi POST warp_apply "$best"
confirm_change
grep -qx 'USQUE_PORT="8443"' "$FSR_CONF"
grep -qx 'USQUE_ENDPOINT="162.159.197.2"' "$FSR_CONF"
[ "$(wc -l < "$FSR_RUN/restarts")" -eq 1 ]
cgi POST warp_apply "$best"
expect_failure 409
"$FSR_SCRIPTS/usque-openwrt.sh"
grep -qx -- '-P' "$FSR_RUN/tunnel.args"
grep -qx '8443' "$FSR_RUN/tunnel.args"
grep -qx -- '-s' "$FSR_RUN/tunnel.args"
grep -qx 'consumer-masque.cloudflareclient.com' "$FSR_RUN/tunnel.args"
jq -e '.endpoint_h2_v4==.endpoint_v4 and .endpoint_v4=="162.159.197.2" and .private_key=="fixture-only"' "$FSR_RUN/usque-profile.json" >/dev/null
cmp "$box/orig.json" "$FSR_USQUE_DIR/config.json"
echo 'PASS: 54 candidates, no match, expiry, guarded apply and private managed launch profile'

cgi POST warp_migrate_test '{}'
jq -e '.ok and .installed==false' "$box/json" >/dev/null
cat > "$FSR_BIN/warp-cli" <<'CLI'
#!/bin/sh
[ "$1" = -config ] && [ "$2" = "$FSR_ETC/usque/config.json" ] && [ "$3" = -timeout ] &&
  [ "$5" = -transport ] && [ -d "$FSR_RUN/update.lock" ] || exit 1
echo called >> "$FSR_RUN/cli.calls"
if [ -f "$FSR_RUN/bad-cli" ]; then echo "not a trace"; exit 0; fi
case "$6" in
  auto) [ "$4" = 8s ] || exit 1
        echo 'transport=h2 migrated=false loc=DE colo=FRA warp=on' ;;
  h3) [ "$4" = 20s ] && [ "$7" = -donor ] && [ "$8" = env ] && [ -z "${WARP_DONOR_ADDR:-}" ] &&
      grep -qx 'WARP_DONOR_ADDR=127.0.0.1:1080' "$WARP_DONOR_ENV_FILE" || exit 1
      echo 'transport=h3 migrated=true loc=NL colo=AMS warp=plus' ;;
  *) exit 1 ;;
esac
CLI
chmod 755 "$FSR_BIN/warp-cli"
for donor in '999.0.0.1:80' '127.0.0.1:0' '127.0.0.1:65536' 'user@host:1080' '1.2.3.4:80;id'; do
  cgi POST warp_migrate_test "{\"donor\":\"$donor\"}"
  expect_failure 400
done
[ ! -e "$FSR_RUN/cli.calls" ]
cgi POST warp_migrate_test '{}'
jq -e '.ok and .loc=="DE" and .colo=="FRA" and .transport=="h2" and .warp=="on" and .migrated==false' "$box/json" >/dev/null
cgi POST warp_migrate_test '{"donor":"127.0.0.1:1080"}'
jq -e '.ok and .loc=="NL" and .colo=="AMS" and .warp=="plus" and .migrated' "$box/json" >/dev/null
if ls "$FSR_RUN"/preview.* >/dev/null 2>&1; then exit 1; fi
if grep -Fq '127.0.0.1:1080' "$box/response" "$FSR_LOG" "$FSR_CONF"; then exit 1; fi
touch "$FSR_RUN/bad-cli"
cgi POST warp_migrate_test '{}'
expect_failure 502
[ "$(wc -l < "$FSR_RUN/restarts")" -eq 1 ]
cmp "$box/orig.json" "$FSR_USQUE_DIR/config.json"
echo 'PASS: optional warp-cli, validated temporary donor, direct/QUIC trace and malformed output'

# No live GitHub downloads. Synthetic ELF headers are never executed.
[ "$FSR_SBIN" = "$box/bin" ] && [ "$FSR_SCRIPTS" = "$box/share/scripts" ] || exit 1
opera="$FSR_SBIN/opera-proxy"
{
  printf '\177ELF\002\001\001'
  dd if=/dev/zero bs=9 count=1 2>/dev/null
  printf '\002\000\267\000\001\000\000\000'
  dd if=/dev/zero bs=65512 count=1 2>/dev/null
} > "$FSR_RUN/elf"
digest="$(sha256sum "$FSR_RUN/elf" | awk '{print $1}')"
asset=opera-proxy.linux-arm64
jq -cn --arg hash "$digest" --arg file "$asset" '
  {tag_name:"v1.33.0",assets:[{name:$file,state:"uploaded",size:65536,
    browser_download_url:("https://github.com/Alexey71/opera-proxy/releases/download/v1.33.0/"+$file),
    digest:("sha256:"+$hash)}]}' > "$box/valid"
install_error() {
  cgi POST opera_install '{}'
  expect_failure "$1"
  jq -e --arg code "$2" '.code==$code and .opera.last_reason=="" and .opera.log_tail==[]' "$box/json" >/dev/null
  [ ! -f "$opera" ] && [ ! -e "$FSR_RUN/update.lock" ] && [ ! -e "$FSR_RUN/arm.state" ] || exit 1
}
echo amd64 > "$FSR_RUN/arch"
install_error 409 unsupported
echo arm64 > "$FSR_RUN/arch"
for invalid in '.assets[0].size=65535' '.assets[0].size=65537' '.assets[0].size=16777217' \
  '.assets[0].browser_download_url="http://invalid"' '.assets+=.assets' '.assets[0].state="new"'; do
  jq "$invalid" "$box/valid" > "$FSR_RUN/release"
  install_error 422 invalid_binary
done
cp "$box/valid" "$FSR_RUN/release"
cp "$FSR_RUN/elf" "$box/valid-elf"
printf '\050' | dd of="$FSR_RUN/elf" bs=1 seek=18 conv=notrunc 2>/dev/null
install_error 422 invalid_binary
cp "$box/valid-elf" "$FSR_RUN/elf"
for bad in 'sha256:short' "sha256:$(printf '%064d' 0)"; do
  jq --arg bad "$bad" '.assets[0].digest=$bad' "$box/valid" > "$FSR_RUN/release"
  install_error 422 integrity_failed
done
jq 'del(.assets[0].digest) | .assets+=[{name:"SHA256SUMS"}]' "$box/valid" > "$FSR_RUN/release"
printf '%064d  %s\n' 0 "$asset" > "$FSR_RUN/sums"
install_error 422 integrity_failed
printf '%s  %s\n' "$digest" "$asset" > "$FSR_RUN/sums"
install_ok() {
  cgi POST opera_install '{}'
  jq -e --argjson verified "$1" '.ok and .verified==$verified and (.opera.running|not)
    and .opera.last_reason=="" and .opera.log_tail==[]' "$box/json" >/dev/null
  # MSYS emulates -x using magic bytes and does not recognize Linux ELF.
  case "$(uname -s)" in
    MSYS*|MINGW*) ;;
    *) [ -x "$opera" ] && jq -e '.opera.installed' "$box/json" >/dev/null || exit 1 ;;
  esac
  [ ! -e "$FSR_RUN/update.lock" ] && [ ! -e "$FSR_RUN/arm.state" ] || exit 1
  cmp "$box/valid-elf" "$opera"
}
[ ! -e "$FSR_RUN/opkg-log" ]
install_ok true
grep -qx 'install hev-socks5-tunnel' "$FSR_RUN/opkg-log"
jq -e '.opera | .mode=="local_proxy" and .tun_installed==false and .tun_up==false and .tun_iface=="opera0"' "$box/json" >/dev/null
touch "$FSR_RUN/hev-available"
rm "$opera"
jq 'del(.assets[0].digest)' "$box/valid" > "$FSR_RUN/release"
install_ok false
jq -e '.opera.tun_installed and (.opera.tun_up|not)' "$box/json" >/dev/null
rm "$opera"
cp "$box/valid" "$FSR_RUN/release"
install_ok true
[ "$(wc -l < "$FSR_RUN/opkg-log")" -eq 2 ]
cgi POST opera_install '{}'
expect_failure 409
cmp "$box/valid-elf" "$opera"
case "$(uname -s)" in MSYS*|MINGW*) printf '#!/bin/sh\nexit 1\n' > "$opera" ;; esac
rm "$FSR_ETC/usque.owned"
cgi POST opera_auto_fallback '{"enable":1,"region":"JP"}'
expect_failure 400
cgi POST opera_auto_fallback '{"enable":1,"region":"AS"}'
jq -e '.ok and .opera.auto_fallback==1 and .opera.region=="AS" and .opera.enabled==0 and (.opera.running|not)
  and .opera.last_reason=="" and .opera.log_tail==[]' "$box/json" >/dev/null
confirm_change
grep -qx 'OPERA_AUTO_FALLBACK="1"' "$FSR_CONF"
[ ! -e "$FSR_ETC/usque.owned" ]
echo 'Managed by FSR' > "$FSR_ETC/usque.owned"
echo 'PASS: Opera install, architecture, release origin, size, digests, atomic no-clobber and guarded opt-in'

# Check watchdog sequencing without touching real processes or routes.
cat > "$FSR_SCRIPTS/routes-sync.sh" <<'ROUTES'
#!/bin/sh
[ -d "$FSR_RUN/update.lock" ] && [ -f "$FSR_RUN/usque-failopen" ] || exit 1
echo "$*" >> "$FSR_RUN/route-events"
case "$*" in
  'up wpfixture') [ "${FSR_WARP_RECOVER:-}" = 1 ] && [ ! -e "$FSR_RUN/bad-routes" ] || exit 1
    echo wpfixture > "$FSR_RUN/active-tunnel"
    echo 'default wpfixture 19900 199' > "$FSR_RUN/routes.applied"
    echo 'default dev wpfixture scope link metric 19900' > "$FSR_RUN/current-route" ;;
  'up opera0') [ -f "$FSR_RUN/has-tun" ] || exit 1
    echo opera0 > "$FSR_RUN/active-tunnel"
    echo 'default opera0 19900 199' > "$FSR_RUN/routes.applied"
    echo 'default dev opera0 scope link metric 19900' > "$FSR_RUN/current-route" ;;
  'down wpfixture')
    if ! grep -qx opera0 "$FSR_RUN/active-tunnel" 2>/dev/null; then
      rm -f "$FSR_RUN/active-tunnel" "$FSR_RUN/routes.applied" "$FSR_RUN/current-route"
    fi ;;
  *) exit 1 ;;
esac
ROUTES
cat > "$FSR_SCRIPTS/opera-proxy.sh" <<'PROXY'
#!/bin/sh
if [ "${0##*/}" = api.cgi ]; then
  fsr_opera_status() { echo '{}'; }
  return 0
fi
[ -d "$FSR_RUN/update.lock" ] || exit 1
case "$1" in
  apply) exit 0 ;;
  fallback) [ -f "$FSR_RUN/usque-failopen" ] && touch "$FSR_RUN/opera-auto" ;;
  status)
    if [ -f "$FSR_RUN/has-tun" ]; then echo '{"running":true,"tun_up":true}'
    else echo '{"running":true,"tun_up":false}'; fi ;;
  recover) [ ! -f "$FSR_RUN/usque-failopen" ] && rm -f "$FSR_RUN/opera-auto" ;;
  *) exit 1 ;;
esac
PROXY
watchdog="$FSR_SCRIPTS/usque-watchdog.sh"
cp "$FSR_CONF" "$box/saved.conf"
rm "$FSR_RUN/healthy"
mkdir "$FSR_RUN/update.lock"
"$watchdog"
rmdir "$FSR_RUN/update.lock"
[ ! -e "$FSR_RUN/usque-fails" ]
"$watchdog"
[ ! -e "$FSR_RUN/usque-failopen" ] && [ ! -e "$FSR_RUN/route-events" ] || exit 1
grep -q '^1 ' "$FSR_RUN/usque-fails"
"$watchdog"
[ -f "$FSR_RUN/usque-failopen" ] && [ -f "$FSR_RUN/opera-auto" ] || exit 1
grep -qx 'down wpfixture' "$FSR_RUN/route-events"
if grep -q 'up opera0' "$FSR_RUN/route-events"; then exit 1; fi
touch "$FSR_RUN/has-tun"
grep -qx h2 "$FSR_RUN/usque-mode"
"$FSR_SCRIPTS/usque-openwrt.sh"
grep -qx -- '--http2' "$FSR_RUN/tunnel.args"
grep -qx '443' "$FSR_RUN/tunnel.args"
grep -Fqx "$FSR_USQUE_DIR/config.json" "$FSR_RUN/tunnel.args"
[ ! -f "$FSR_RUN/usque-probe-time" ]
"$watchdog"
"$watchdog"
grep -qx h3 "$FSR_RUN/usque-mode"
grep -qx opera0 "$FSR_RUN/active-tunnel"
[ "$(grep -cx 'up opera0' "$FSR_RUN/route-events")" = 1 ]
"$FSR_SCRIPTS/usque-openwrt.sh"
grep -qx '8443' "$FSR_RUN/tunnel.args"
if grep -qx -- '--http2' "$FSR_RUN/tunnel.args"; then exit 1; fi
grep -qx '162.159.197.2 8443 h3' "$FSR_RUN/usque-candidate"
[ -s "$FSR_RUN/usque-probe-time" ]
stamp="$(($(date +%s) - 15))"
echo "$stamp" > "$FSR_RUN/usque-probe-time"
"$watchdog"
"$watchdog"
grep -qx "$stamp" "$FSR_RUN/usque-probe-time"
grep -qx h2 "$FSR_RUN/usque-mode"
[ "$(wc -l < "$FSR_RUN/restarts")" -eq 4 ]
[ ! -e "$FSR_RUN/usque-sni" ] # explicitly pinned to the default name
touch "$FSR_RUN/healthy" "$FSR_RUN/bad-routes"
if "$watchdog"; then exit 1; fi
[ -f "$FSR_RUN/usque-failopen" ] && [ -f "$FSR_RUN/opera-auto" ] || exit 1
rm "$FSR_RUN/bad-routes"
"$watchdog"
[ "$(tail -n 1 "$FSR_RUN/route-events")" = 'up wpfixture' ]
[ ! -e "$FSR_RUN/usque-failopen" ] && [ ! -e "$FSR_RUN/usque-fails" ] && [ ! -e "$FSR_RUN/opera-auto" ] || exit 1
# An adopted tunnel remains strictly read-only. Its FSR fallback still works.
rm "$FSR_ETC/usque.owned" "$FSR_RUN/healthy" "$FSR_RUN/link"
"$watchdog"
"$watchdog"
grep -qx opera0 "$FSR_RUN/active-tunnel"
[ -e "$FSR_RUN/opera-auto" ]
touch "$FSR_RUN/link" "$FSR_RUN/healthy"
"$watchdog"
grep -qx wpfixture "$FSR_RUN/active-tunnel"
[ ! -e "$FSR_RUN/usque-fails" ] && [ ! -e "$FSR_RUN/update.lock" ] && [ ! -e "$FSR_RUN/opera-auto" ] || exit 1
[ "$(wc -l < "$FSR_RUN/restarts")" -eq 4 ]
echo 'PASS: adopted WARP fallback and recovery without service ownership'
cmp "$box/saved.conf" "$FSR_CONF"
cmp "$box/orig.json" "$FSR_USQUE_DIR/config.json"
echo 'PASS: watchdog lock, two failures, Fail-Open, H2/H3, probe cooldown, retry and safe recovery'

# Verify the panel contract against the real CGI, lock, checkpoint and launcher.
echo 'Managed by FSR' > "$FSR_ETC/usque.owned"
for input in '{}' 'null' '{"sni":null}' '{"sni":42}' '{"sni":"a.com"}{}' \
  '{"sni":"bad..name"}' '{"sni":"NAME.example"}' '{"sni":"-a.com"}' \
  '{"sni":"ya.ru\n"}' '{"sni":"\u0000"}' '{"sni":"example.com -s x"}' \
  '{"sni":"https://vk.com/"}' '{"sni":"127.0.0.1"}'; do
  cgi POST set_warp_sni "$input"
  expect_failure 400
  jq -e '.code=="bad_sni"' "$box/json" >/dev/null
done
(
  export FSR_BACKUP="$FSR_RUN/healthy/blocked"
  cgi POST set_warp_sni '{"sni":"vk.com"}'
  expect_failure 500
  jq -e '.code=="backup_failed"' "$box/json" >/dev/null
)
cmp "$box/saved.conf" "$FSR_CONF"
[ ! -e "$FSR_RUN/arm.state" ] && [ "$(wc -l < "$FSR_RUN/restarts")" -eq 4 ] || exit 1
echo ya.ru > "$FSR_RUN/usque-sni"
cp "$box/fresh" "$FSR_RUN/warp-probe.json"
echo '1 1' > "$FSR_RUN/usque-fails"
cgi POST set_warp_sni '{"sni":"edge-1.example"}'
jq -e '.ok and .armed and .usque_sni=="edge-1.example"' "$box/json" >/dev/null
cp "$box/json" "$box/pending"
cgi POST set_warp_sni '{"sni":""}'
expect_failure 409
cp "$box/pending" "$box/json"
confirm_change
grep -qx 'USQUE_SNI="edge-1.example"' "$FSR_CONF"
for item in usque-sni usque-fails usque-candidate warp-probe.json; do [ ! -e "$FSR_RUN/$item" ]; done
[ "$(wc -l < "$FSR_RUN/restarts")" -eq 5 ]
cgi GET status
jq -e '.usque_sni=="edge-1.example" and .config.usque_sni==.usque_sni and .usque.active_sni==""' "$box/json" >/dev/null
echo ya.ru > "$FSR_RUN/usque-sni"
"$FSR_SCRIPTS/usque-openwrt.sh"
grep -A1 -x -- '-s' "$FSR_RUN/tunnel.args" | grep -Fxq edge-1.example
cp "$box/fresh" "$FSR_RUN/warp-probe.json"
cgi POST warp_apply "$best"
expect_failure 409
cgi POST warp_probe
jq -e '.sni=="edge-1.example" and .best.latency_ms==12' "$box/json" >/dev/null
grep -Fq -- '--resolve edge-1.example:8443:162.159.197.2 ' "$FSR_RUN/probe.args"
cgi POST set_warp_sni '{"sni":""}'
confirm_change
grep -qx 'USQUE_SNI=""' "$FSR_CONF"
[ ! -e "$FSR_RUN/usque-sni" ] && [ ! -e "$FSR_RUN/warp-probe.json" ] || exit 1
"$FSR_SCRIPTS/usque-openwrt.sh"
if grep -qx -- '-s' "$FSR_RUN/tunnel.args"; then exit 1; fi
cgi GET status
jq -e '.usque_sni=="" and .config.usque_sni=="" and .usque.active_sni==""' "$box/json" >/dev/null
echo 'PASS: SNI validation, guarded save and reset, stale selection, status and launch priority'

# Two new failures per attempt, no rotation on a healthy tick, lock or pending edit.
cp "$FSR_CONF" "$box/auto.conf"
rm -f "$FSR_RUN/healthy" "$FSR_RUN/usque-mode" "$FSR_RUN/usque-probe-time" "$FSR_RUN/probe.args"
mkdir "$FSR_RUN/update.lock"
"$watchdog"
rmdir "$FSR_RUN/update.lock"
[ ! -e "$FSR_RUN/usque-fails" ] && [ ! -e "$FSR_RUN/usque-sni" ] || exit 1
echo 'fixture pending' > "$FSR_RUN/arm.state"
"$watchdog"
"$watchdog"
[ ! -e "$FSR_RUN/usque-sni" ] && [ "$(wc -l < "$FSR_RUN/restarts")" -eq 6 ] || exit 1
rm "$FSR_RUN/arm.state"
touch "$FSR_RUN/healthy"
"$watchdog"
rm "$FSR_RUN/healthy"
"$watchdog"
[ ! -e "$FSR_RUN/usque-sni" ]
cp "$box/fresh" "$FSR_RUN/warp-probe.json"
"$watchdog"
[ ! -e "$FSR_RUN/warp-probe.json" ]
grep -qx h2 "$FSR_RUN/usque-mode"
grep -Fxq www.google.com "$FSR_RUN/usque-sni"
"$FSR_SCRIPTS/usque-openwrt.sh"
grep -A1 -x -- '-s' "$FSR_RUN/tunnel.args" | grep -Fxq www.google.com
"$watchdog"
grep -Fxq www.google.com "$FSR_RUN/usque-sni"
"$watchdog"
grep -qx h3 "$FSR_RUN/usque-mode"
grep -Fxq ya.ru "$FSR_RUN/usque-sni"
grep -Fq -- '--resolve ya.ru:8443:162.159.197.2 ' "$FSR_RUN/probe.args"
"$FSR_SCRIPTS/usque-openwrt.sh"
grep -A1 -x -- '-s' "$FSR_RUN/tunnel.args" | grep -Fxq ya.ru
"$watchdog"
"$watchdog"
grep -qx h2 "$FSR_RUN/usque-mode"
[ ! -e "$FSR_RUN/usque-sni" ]
"$FSR_SCRIPTS/usque-openwrt.sh"
if grep -qx -- '-s' "$FSR_RUN/tunnel.args"; then exit 1; fi
[ "$(wc -l < "$FSR_RUN/restarts")" -eq 9 ]
cgi POST warp_probe
jq -e '.sni=="consumer-masque.cloudflareclient.com" and .best.latency_ms==12' "$box/json" >/dev/null
grep -Fq -- '--resolve consumer-masque.cloudflareclient.com:8443:162.159.197.2 ' "$FSR_RUN/probe.args"
"$watchdog"
"$watchdog"
touch "$FSR_RUN/healthy"
"$watchdog"
[ ! -e "$FSR_RUN/usque-fails" ]
grep -Fxq www.google.com "$FSR_RUN/usque-sni"
cmp "$box/auto.conf" "$FSR_CONF"
rm "$FSR_ETC/usque.owned" "$FSR_RUN/healthy"
"$watchdog"
"$watchdog"
grep -Fxq www.google.com "$FSR_RUN/usque-sni"
[ "$(wc -l < "$FSR_RUN/restarts")" -eq 10 ]
echo 'PASS: managed automatic SNI cycle, effective TLS probe, retention and foreign tunnel isolation'

echo 'Managed by FSR' > "$FSR_ETC/usque.owned"
touch "$FSR_RUN/healthy"
"$watchdog"
touch "$FSR_RUN/bad-restart"
cgi POST set_warp_sni '{"sni":"vk.com"}'
expect_failure 502
jq -e '.code=="restart_failed"' "$box/json" >/dev/null
[ -s "$FSR_RUN/arm.state" ]
read -r arm_token saved_id < "$FSR_RUN/arm.state"
"$FSR_SCRIPTS/rollback-arm.sh" confirm "$arm_token"
echo 'fsr_set_conf() { return 1; }' >> "$FSR_LIB"
cgi POST set_warp_sni '{"sni":"ya.ru"}'
expect_failure 500
jq -e '.code=="save_failed"' "$box/json" >/dev/null
grep -qx 'USQUE_SNI="vk.com"' "$FSR_CONF"
[ "$(wc -l < "$FSR_RUN/restarts")" -eq 11 ]
"$FSR_SCRIPTS/rollback-arm.sh" confirm "$(awk '{print $1}' "$FSR_RUN/arm.state")"
echo 'PASS: SNI restart and write failures are reported and rollback stays armed'

# Restore the checkpoint from the failed restart through the real rollback path.
rm "$FSR_RUN/bad-restart"
printf '#!/bin/sh\n[ -d "$FSR_RUN/update.lock" ] && [ "$1" = apply ]\n' > "$FSR_SCRIPTS/smartdns-sync.sh"
echo ya.ru > "$FSR_RUN/usque-sni"
echo '1 1' > "$FSR_RUN/usque-fails"
cp "$box/fresh" "$FSR_RUN/warp-probe.json"
cgi POST rollback "{\"id\":\"$saved_id\"}"
jq -e '.ok' "$box/json" >/dev/null
cmp "$box/auto.conf" "$FSR_CONF"
cmp "$box/orig.json" "$FSR_USQUE_DIR/config.json"
for item in usque-sni usque-fails usque-mode warp-probe.json; do [ ! -e "$FSR_RUN/$item" ]; done
[ "$(wc -l < "$FSR_RUN/restarts")" -eq 12 ]
echo 'PASS: SNI rollback restores the configured policy and discards temporary choices'
