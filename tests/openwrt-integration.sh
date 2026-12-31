#!/bin/sh
# Isolated CGI contract tests. No network calls, real package writes or system services.
set -eu
ROOT="$(CDPATH= cd -- "$(dirname "$0")/.." && pwd)"
box="$(mktemp -d "${TMPDIR:-/tmp}/fsr-openwrt.XXXXXX")"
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
sed 's|../share/fsr/scripts|../share/scripts|' "$ROOT/bin/fsr" > "$FSR_BIN/fsr"
for f in "$FSR_BIN/fsr" "$FSR_LIB" "$FSR_SCRIPTS/platform.sh" "$FSR_SCRIPTS/selfcheck.sh" \
         "$FSR_SCRIPTS/updater.sh" "$FSR_WWW/cgi-bin/api.cgi"; do
  sed "s|/tmp/fsr-last-selfcheck|$box/run/last-selfcheck|g;s|/etc/init.d/d2k|$box/etc/init.d/d2k|g;s|/opt/d2k/|$box/d2k/|g;s|/tmp/d2k/|$box/traffic/|g;s|/tmp/d2k |$box/traffic |g;s|/var/log|$box/var/log|g;s|/opt/etc/init.d/S99d2k|$box/bridge/S99d2k|g;s|/etc/config/smartdns|$box/system-dns|g" \
    "$f" > "$box/rewrite"
  cat "$box/rewrite" > "$f"
done
mkdir -p "$box/etc/init.d" "$box/traffic" "$box/bridge"
printf 'MOD_SMARTDNS="0"\nSMARTDNS_MODE="external"\nUSQUE_IFACE="wpfixture"\n' > "$FSR_CONF"
cat >> "$FSR_SCRIPTS/platform.sh" <<'PKG'
opkg() { echo "$*" >> "$FSR_RUN/opkg"; return 1; }
apk() {
  printf '%s\n' "$*" >> "$FSR_RUN/apk"
  case "$*" in
    --print-arch) echo aarch64_cortex-a53 ;;
    'list --manifest d2k') echo 'd2k 1.0-r7' ;;
    'info -e smartdns') [ -f "$FSR_RUN/version" ] ;;
    'list --manifest smartdns')
      [ -s "$FSR_RUN/version" ] || return 1
      echo "smartdns $(cat "$FSR_RUN/version")" ;;
    'list -u smartdns') echo 'smartdns-2.0-r1 aarch64 {smartdns} (GPL-3.0) [upgradable from: smartdns-1.0-r0]' ;;
    update) return 0 ;;
    'upgrade smartdns')
      [ -d "$FSR_RUN/update.lock" ] && [ -s "$FSR_RUN/arm.state" ] || return 1
      echo '2.0-r1' > "$FSR_RUN/version" ;;
    *) return 1 ;;
  esac
}
PKG
cat >> "$FSR_LIB" <<'STUB'
FSR_INIT=:
nft() { return 1; }
pidof() {
  [ -f "$FSR_RUN/processes" ] || return 1
  case "$1" in d2kd|d2kc|d2ktg) echo 34129 ;; *) return 1 ;; esac
}
ip() { [ "$*" = 'link show wpfixture' ] && [ -s "$FSR_RUN/warp" ]; }
nslookup() { printf 'Name: example.org\nAddress: 192.0.2.17\n'; }
timeout() {
  [ "$1 $2" = '3 nslookup' ] || return 1
  echo "$3" >> "$FSR_RUN/bounded-dns"
  shift 2; nslookup "$@"
  if [ -e "$FSR_RUN/partial-dns" ]; then return 124; fi
}
curl() (
  case "$*" in
    '-q --proto =https --proto-redir =https '*'/dns-query?dns=AAABAAABAAAAAAAABm9wZW5haQNjb20AAAEAAQ')
      printf '200 0.01'; exit 0 ;;
    *'--proto =http,https --proto-redir =http,https '*'https://example.org') ;;
    *'--proto =http,https --proto-redir =http,https '*'https://store.supercell.com/brawlstars')
      case "$*" in *'--interface opera0 -4 --noproxy '*)
        touch "$FSR_RUN/opera-path" ;;
      esac ;;
    *) exit 1 ;;
  esac
  file= direct=direct
  while [ "$#" -gt 0 ]; do
    case "$1" in
      -o) shift; file=$1 ;;
      -x)
        shift
        [ "$1" = "$(cat "$FSR_RUN/proxy-url")" ] || exit 91
        printf '%s\n' "$1" >> "$FSR_RUN/proxy-used"
        [ "$2" = --noproxy ] && [ -z "$3" ] || exit 92
        if [ -f "$FSR_RUN/proxy-down" ]; then printf '000 0.1 0'; exit 7; fi
        direct=opera ;;
      --interface)
        shift
        case "$1" in wpfixture) direct=warp ;; opera0) direct=opera ;; *) exit 1 ;; esac ;;
    esac
    shift
  done
  if [ "$direct" = direct ] && [ -f "$FSR_RUN/search-start" ]; then
    cp "$FSR_RUN/search-start" "$FSR_RUN/../traffic/live.json"
  fi
  if [ "$direct" = opera ]; then touch "$FSR_RUN/used-opera"; fi
  case "$file" in
    "$FSR_RUN"/probe.*) cat "$FSR_RUN/$direct.body" > "$file" ;;
    /dev/null) ;;
    *) exit 1 ;;
  esac
  if [ "$direct" = direct ] && [ -f "$FSR_RUN/direct.silent" ]; then exit 28; fi
  printf '%s 0.02 2500' "$(cat "$FSR_RUN/$direct")"
  if [ -f "$FSR_RUN/$direct.rc" ]; then exit "$(cat "$FSR_RUN/$direct.rc")"; fi
)
STUB
probe() {
  echo "$1" > "$FSR_RUN/direct"
  printf '%s' "$2" > "$FSR_RUN/direct.body"
  echo "${3:-}" > "$FSR_RUN/warp"
  [ -n "${3:-}" ] || : > "$FSR_RUN/warp"
  printf '%s' "${4:-<html></html>}" > "$FSR_RUN/warp.body"
  cgi POST probe_site '{"domain":"example.org"}'
  jq -e '.ok' "$box/json" >/dev/null
  for f in "$FSR_RUN"/probe.*; do [ ! -e "$f" ]; done
}
for code in 500 502 503 504 599; do
  probe "$code" 'busy'
  jq -e --arg c "$code" '.action=="server_error" and (.title|contains($c)) and
    .checks[1].status=="warn" and .checks[2].status=="skip" and (.possible_geoblock|not)' "$box/json" >/dev/null
done
[ "$(wc -l < "$FSR_RUN/bounded-dns")" -eq 5 ]
# Only the direct request creates the first live search. The response must
# contain measurements, but cannot present a transient timeout as a verdict.
printf '%s\n' '{"searches":[{"target":"CDN.Example.org","phase":"выводим план"}]}' > "$FSR_RUN/search-start"
echo 28 > "$FSR_RUN/direct.rc"
probe 000 '' 200
jq -e '.d2k_searching == true and .d2k_phase=="выводим план" and .d2k_step==4 and
  .action=="d2k_searching" and .checks[1].http_code=="000" and .checks[1].timed_out and
  .checks[2].http_code=="200" and (.possible_geoblock|not)' "$box/json" >/dev/null
rm "$FSR_RUN/search-start" "$FSR_RUN/direct.rc"
probe 200 'direct' 200
jq -e '.d2k_searching and .action=="ok" and .checks[1].status=="ok"' "$box/json" >/dev/null
printf '%s\n' '{"active_searches":[{"domain":"example.org","step":3}]}' > "$box/traffic/live.json"
touch "$FSR_RUN/direct.silent"
probe 000 ''
jq -e '.d2k_searching and .d2k_step==3 and .action=="d2k_searching" and
  .checks[1].http_code=="000" and .checks[1].timed_out and .checks[2].status=="skip"' "$box/json" >/dev/null
rm "$FSR_RUN/direct.silent"
printf '%s\n' '{"searches":[{"target":"example.org","phase":"Подтверждено"},{"target":"notexample.org"}]}' > "$box/traffic/live.json"
probe 000 '' 200
jq -e '.d2k_searching == false and .d2k_step==null and .d2k_phase==null and .action=="warp"' "$box/json" >/dev/null
rm "$box/traffic/live.json"
echo 'PASS: probe_site detects D2K triggered by direct curl and preserves real replies and completed verdicts'
touch "$FSR_RUN/partial-dns"
probe 200 'partial'
jq -e '.action=="dns" and .checks[0].status=="fail"' "$box/json" >/dev/null
rm "$FSR_RUN/partial-dns"
cgi POST test_ai_providers '{}'
jq -e '.ok and (.providers|length)>0 and all(.providers[]; .ok)' "$box/json" >/dev/null
echo 'PASS: 5xx without WARP, bounded site DNS and HTTPS-only DoH'
probe 403 'Access denied'
jq -e '.action=="denied" and .title=="Сайт отказал в доступе (HTTP 403)" and
  (.recommendation | contains("не подтверждена") and contains("авторизац")) and
  (.checks[1].detail|contains("гео")|not) and .checks[2].status=="skip" and
  .geoblock==false and .checks[1].http_code=="403" and .checks[2].http_code=="000"' "$box/json" >/dev/null
probe 403 "$(printf '%02048d' 0)geoblock"
jq -e '.action=="denied"' "$box/json" >/dev/null
probe 451 'unavailable'
jq -e '.action=="geoblock" and .title=="Вероятная гео-блокировка (HTTP 451)" and (.recommendation|contains("зарубежн"))' "$box/json" >/dev/null
for marker in 'block access from your country' 'NOT AVAILABLE IN YOUR COUNTRY' 'GeoBlock'; do
  probe 403 "private-marker $marker" 403
  jq -e '.action=="geoblock" and .geoblock and .title=="Вероятная гео-блокировка (HTTP 403)" and (.recommendation|contains("зарубежн"))' "$box/json" >/dev/null
  if grep -Fq private-marker "$box/json"; then exit 1; fi
done
probe 200 'not available in your country' 503
jq -e '.action=="geoblock"' "$box/json" >/dev/null
# A sibling in the same service must not mark the bare domain as already routed.
echo '192.0.2.8 # store.example.org (store.example.org)' > "$FSR_ETC/presets/custom.list"
probe 403 'captcha' 200
jq -e '.action=="warp" and .in_warp==false and .geoblock==false and .warp_geoblock==false and
  .checks[1].http_code=="403" and .checks[2].http_code=="200" and (.title|contains("гео")|not) and (.recommendation|contains("зарубежн")|not)' "$box/json" >/dev/null
probe 451 'blocked' 200
jq -e '.action=="warp" and .geoblock and .checks[1].http_code=="451" and
  (.recommendation|contains("зарубежн")|not)' "$box/json" >/dev/null
echo '192.0.2.17 # Games (EXAMPLE.ORG)' >> "$FSR_ETC/presets/custom.list"
probe 200 'normal' 200 'not available in your country'
jq -e '.in_warp and .geoblock==false and .warp_geoblock and .checks[2].status=="warn"' "$box/json" >/dev/null
probe 200 'normal' 451
jq -e '.geoblock==false and .warp_geoblock and .checks[2].http_code=="451"' "$box/json" >/dev/null
[ ! -e "$FSR_RUN/used-opera" ]
jq -e 'all(.checks[]; .id!="opera")' "$box/json" >/dev/null
# Stub ownership and readiness here. linux-netns.sh covers the socket,
# argv, PID and real interface checks.
cat >> "$FSR_SCRIPTS/opera-proxy.sh" <<'TUN'
fsr_opera_tun_up() { [ -f "$FSR_RUN/owned-tun" ]; }
fsr_opera_owned() {
  [ -s "$FSR_RUN/proxy-url" ] || return 1
  _op_pid=777; _op_socks=0
  if grep -q '^socks5h:' "$FSR_RUN/proxy-url"; then _op_socks=1; fi
}
fsr_opera_listening() { [ "$1" = 777 ] && [ ! -e "$FSR_RUN/proxy-unowned" ]; }
TUN
touch "$FSR_RUN/owned-tun"
echo 200 > "$FSR_RUN/opera"
echo '<html>Private Opera page</html>' > "$FSR_RUN/opera.body"
probe 403 'access denied' 451
jq -e '.possible_geoblock and (.geoblock|not) and .warp_geoblock and (.opera_geoblock|not)
  and .checks[4].id=="opera" and .checks[4].status=="ok" and .checks[4].http_code=="200"' "$box/json" >/dev/null
[ -e "$FSR_RUN/used-opera" ]
for input in '{"domain":"store.supercell.com","path":"/brawlstars"}' \
  '{"domain":"https://store.supercell.com/brawlstars?private-marker=1#frag"}'; do
  cgi POST probe_site "$input"
  jq -e '.ok and .domain=="store.supercell.com" and .possible_geoblock and .checks[4].status=="ok"' "$box/json" >/dev/null
  if grep -Fq private-marker "$box/json"; then exit 1; fi
  rm "$FSR_RUN/opera-path"
done
echo 'private-marker block access from your country' > "$FSR_RUN/opera.body"
probe 451 'unavailable' 200
jq -e '(.possible_geoblock|not) and .opera_geoblock and .checks[4].status=="warn"' "$box/json" >/dev/null
if grep -Fq private-marker "$box/json"; then exit 1; fi
echo 000 > "$FSR_RUN/opera"
: > "$FSR_RUN/opera.body"
probe 200 'normal' 200
jq -e '(.possible_geoblock|not) and .checks[4].status=="fail"' "$box/json" >/dev/null
for code in 400 401 404 405 403; do
  echo "$code" > "$FSR_RUN/opera"
  probe "$code" 'login required' "$code"
  verdict=api; [ "$code" != 403 ] || verdict=waf
  jq -e --arg v "$verdict" '.action==$v and (.possible_geoblock|not) and
    all(.checks[] | select(.id=="direct" or .id=="warp" or .id=="opera"); .status=="ok")' "$box/json" >/dev/null
done
echo 405 > "$FSR_RUN/opera"
probe 405 'not available in your country' 405
jq -e '.geoblock and .action!="api"' "$box/json" >/dev/null
for leg in direct warp opera; do echo 63 > "$FSR_RUN/$leg.rc"; done
for code in 200 206 301 302; do
  echo "$code" > "$FSR_RUN/opera"
  probe "$code" 'large response' "$code"
  jq -e '.action=="ok" and all(.checks[1,2,4]; .status=="ok" and (.detail|contains("rc=63")|not))' "$box/json" >/dev/null
done
echo 307 > "$FSR_RUN/opera"
probe 307 'limit' 307
jq -e 'all(.checks[1,2,4]; .status=="fail")' "$box/json" >/dev/null
for leg in direct warp opera; do rm "$FSR_RUN/$leg.rc"; done
echo 200 > "$FSR_RUN/opera"
for proto in http socks5h; do
  echo "$proto://127.0.0.1:18080" > "$FSR_RUN/proxy-url"
  rm -f "$FSR_RUN/used-opera"
  probe 200 ok 200
  cmp "$FSR_RUN/proxy-used" "$FSR_RUN/proxy-url"
  jq -e '.checks[4].status=="ok"' "$box/json" >/dev/null
  rm "$FSR_RUN/proxy-used"
done
touch "$FSR_RUN/proxy-down"
probe 200 ok 200
[ -s "$FSR_RUN/proxy-used" ]
jq -e '.checks[4].status=="ok"' "$box/json" >/dev/null
rm "$FSR_RUN/proxy-used" "$FSR_RUN/proxy-down"
touch "$FSR_RUN/proxy-unowned"
probe 200 ok 200
[ ! -e "$FSR_RUN/proxy-used" ]
jq -e '.checks[4].status=="ok"' "$box/json" >/dev/null
rm "$FSR_RUN/proxy-unowned" "$FSR_RUN/proxy-url"
echo 'PASS: rc 63 limited to accepted statuses, HTTP/SOCKS Opera, owned listener and TUN fallback'
echo 403 > "$FSR_RUN/opera"
probe 403 'block access from your country' 403
jq -e '.action!="waf" and (.possible_geoblock|not)' "$box/json" >/dev/null
echo 28 > "$FSR_RUN/direct.rc"
for code in 200 206 301 302; do
  echo "$code" > "$FSR_RUN/opera"
  probe 000 '' 451
  jq -e '.action=="geoblock" and .possible_geoblock and .checks[1].timed_out' "$box/json" >/dev/null
  probe 000 '' "$code"
  jq -e '.action=="warp" and (.possible_geoblock|not)' "$box/json" >/dev/null
done
echo 56 > "$FSR_RUN/direct.rc"
probe 000 '' 403
jq -e '(.possible_geoblock|not) and (.checks[1].timed_out|not)' "$box/json" >/dev/null
rm "$FSR_RUN/direct.rc"
for code in 000 204 307 403; do
  echo "$code" > "$FSR_RUN/opera"
  probe 451 'blocked' 403
  jq -e '(.possible_geoblock|not)' "$box/json" >/dev/null
done
echo 200 > "$FSR_RUN/opera"
echo 28 > "$FSR_RUN/opera.rc"
probe 403 'access denied' 403
jq -e '(.possible_geoblock|not) and .checks[4].status=="fail"' "$box/json" >/dev/null
rm "$FSR_RUN/opera.rc"
echo 'PASS: matching API and WAF answers neutral, strict three-path evidence and explicit timeouts'
rm "$FSR_RUN/owned-tun" "$FSR_RUN/used-opera"
rm "$FSR_RUN/warp" "$FSR_ETC/presets/custom.list"
echo 'PASS: neutral 403, explicit country markers, 2 KiB cutoff, 451 and WARP outcomes'

cgi GET status
jq -e '.system.platform=="openwrt" and .system.package_manager=="apk" and
  .d2k.present==false and .d2k.live==false and .d2k.flows.top==[]' "$box/json" >/dev/null
for item in 'toggle {"module":"d2k","enable":1}' 'service_restart {"service":"d2ktg"}' \
    'set_tg_backend {"backend":"d2ktg"}' 'd2k_start {}' 'd2k_clear_found {}' \
    'd2k_update_check {}' 'd2k_update_install {}' 'return_to_d2k {}'; do
  cgi POST "${item%% *}" "${item#* }"
  expect_failure 409
  jq -e '.code=="d2k_missing"' "$box/json" >/dev/null
done
[ ! -e "$FSR_RUN/arm.state" ]
sh "$FSR_BIN/fsr" status > "$box/status"
grep -Fq 'D2K       : not installed' "$box/status"
sh "$FSR_SCRIPTS/selfcheck.sh" --json > "$box/check"
jq -e '[.checks[] | select((.id=="d2k_proc" or .id=="d2k_live") and .status=="skip")] | length==2' "$box/check" >/dev/null
echo 'PASS: absent D2K does not change OpenWrt configuration'

echo 1.0-r0 > "$FSR_RUN/version"
cgi POST smartdns_update_check
jq -e '.ok and .available and .current=="1.0-r0" and .latest=="2.0-r1"' "$box/json" >/dev/null
cgi POST smartdns_update_install
jq -e '.ok and .updated' "$box/json" >/dev/null
confirm_change
[ "$(cat "$FSR_RUN/version")" = 2.0-r1 ]
cgi POST smartdns_update_install
expect_failure 409
jq -e '.code=="unchanged"' "$box/json" >/dev/null
[ ! -e "$FSR_RUN/opkg" ]
[ "$(grep -cx 'upgrade smartdns' "$FSR_RUN/apk")" = 2 ]
echo 'PASS: apk SmartDNS check and scoped upgrade, lock, checkpoint and version verification'

live="$box/traffic/live.json"
printf '%s\n' 'Hidden.Example' > "$FSR_ETC/ignored_recs.list"
printf '%s\n' '192.0.2.8 # Games (api.Slow.Example)' > "$FSR_ETC/presets/custom.list"
jq -n '{
  confirms:[{},{}],probes_used:9,linked:true,
  searches:[{target:"Slow.Example",attempts:5},{target:"slow.example",attempts:6},
    {target:"hidden.example",attempts:7},{target:"api.slow.example",attempts:8},
    {target:"done.example",attempts:9,phase:"подтверждено"}],
  groups:[{suffix:"sample.org",shape:3,active:true,evidence:[{target:"a.sample.org"}]}],
  boxes:[{id:"b1",bindings:[{target:"a.sample.org",shape:3,enabled:true},{target:"192.0.2.7",shape:1}]}],
  flow_health:([range(0;16) | {target:("host"+tostring+".example"),transport:17,shape:3,
    family:6,flows:7,moving:2,stalled:0,idle:5,in_kBps:1.04,bytes_in:.,passive:1}] +
    [{target:"b.sample.org",proto:"TLS",family:4,flows:4,moving:0,stalled:4,
      idle:0,in_kBps:3.12,bytes_in:1}])}' > "$live"
cgi GET status
jq -e '.d2k | .present and .live and .controllable==false and .families[0].proto=="QUIC" and
  .confirms_count==2 and .probes_used==9 and .linked==true and
  .boxes[0].active and .boxes[0].bindings[1].proto=="TLS 1.3" and (.flows |
    .receiving==0 and .idle==0 and .no_data==0 and .passive==16 and
    .total==17 and .moving==16 and .stalled==1 and .in_kbps==19.8 and
    (.top|length)==15 and .top[0].target=="b.sample.org" and .top[0].proto=="TLS" and
    .top[1]=={target:"host15.example",proto:"QUIC",family:"IPv6",flows:7,moving:2,
      stalled:0,idle:5,in_kbps:1.04,bytes_in:15})' "$box/json" >/dev/null
jq -e '(.warp_recommendations | map(.target))==["slow.example"] and
  (.d2k.searches | map(.warp_excluded))==[false,false,true,true,false]' "$box/json" >/dev/null
rm "$FSR_ETC/ignored_recs.list" "$FSR_ETC/presets/custom.list"
cgi GET status
jq -e '(.warp_recommendations | map(.target))==["api.slow.example","hidden.example","slow.example"]' "$box/json" >/dev/null
echo 'PASS: D2K suggestions exclude confirmed, ignored and already listed targets by exact hostname'
cgi POST d2k_start
expect_failure 503
jq -e '.code=="d2k_service_missing"' "$box/json" >/dev/null
echo 'PASS: D2K live-only status, per-record aggregates, protocol metadata and top 15'

service="$box/etc/init.d/d2k"
cat > "$service" <<'SERVICE'
#!/bin/sh
if [ "$1" = update-check ]; then
  [ -d "$FSR_RUN/update.lock" ] || exit 1
  echo checked >> "$FSR_RUN/checked"
  exit 0
fi
[ -d "$FSR_RUN/update.lock" ] && [ -s "$FSR_RUN/arm.state" ] || exit 1
echo "$1" >> "$FSR_RUN/service"
[ ! -e "$FSR_RUN/failed" ]
SERVICE
chmod 755 "$service"
mkdir -p "$box/d2k/state"
echo 'MODE=apply' > "$box/d2k/config"
touch "$FSR_RUN/processes" "$live"
sh "$FSR_SCRIPTS/selfcheck.sh" --json > "$box/check"
jq -e '([.checks[] | select((.id=="d2k_proc" or .id=="d2k_live") and .status=="ok")] | length==2) and
       any(.checks[]; .id=="d2k_proc" and (.detail|contains("1.0-r7")))' "$box/check" >/dev/null
echo 'release-01' > "$box/d2k/release-id"
printf 'today\tone.example\tv1\tHTTP 403\tA\ntoday\tother.one.example\tv2\trefused\tB\n' > "$FSR_ETC/d2k_fallback.tsv"
cgi GET 'd2k_issue_report&domain=one.example'
jq -e '.ok and (.markdown|contains("HTTP 403")) and (.markdown|contains("other.one")|not)' "$box/json" >/dev/null
cgi GET 'd2k_issue_report&format=rows&domain=ONE.EXAMPLE'
jq -e '.ok and .domain=="one.example" and [.rows[].domain]==["one.example"]' "$box/json" >/dev/null
cgi GET 'd2k_issue_report&format=rows&domain=new.example'
jq -e '.ok and .domain=="new.example" and .rows==[]' "$box/json" >/dev/null
cgi GET 'd2k_issue_report&format=rows'
jq -e '.ok and .domain=="" and (.rows|length)==2' "$box/json" >/dev/null
for query in 'domain=' 'domain=bad/name' 'domain=one.example&domain=other.example'; do
  cgi GET "d2k_issue_report&$query"; expect_failure 400
done
# OpenWrt can keep its controller and datapath logs on tmpfs.
mkdir -p "$box/traffic/log"
printf '10:41:00 итог поиска: search=18 target=one.example outcome=failed 192.168.1.2\n10:42:00 DNS pilot timeout other.one.example\n' > "$box/traffic/log/d2kc.log"
printf '10:41:01 tcp16 search=18 198.51.100.24 02:aa:bb:cc:dd:ef token=PRIVATE\n' > "$box/traffic/log/d2kd.log"
printf 'today\tone.example\tv1\tHTTP 403 10.0.2.8\tMAC 01-23-45-67-89-ab key=PRIVATE\n' > "$FSR_ETC/d2k_fallback.tsv"
for format in markdown rows; do
  cgi GET "d2k_issue_report&format=$format&domain=one.example"
  if grep -Ei 'other.one.example|192[.]168|10[.]0|198[.]51|aa:bb|01-23|PRIVATE' "$box/json"; then exit 1; fi
  if [ "$format" = rows ]; then
    jq -e '.ok and .log_state=="ok" and (.log_lines|length)==2 and (.log_lines[1]|contains("tcp16"))' "$box/json" >/dev/null
  else
    jq -e '.markdown|contains("```text\n[d2kc.log]") and contains("[d2kd.log]")' "$box/json" >/dev/null
  fi
done
cgi GET 'd2k_issue_report&format=rows&domain=none.example'
jq -e '.log_state=="empty" and .log_lines==[]' "$box/json" >/dev/null
cgi GET 'd2k_issue_report&format=rows'
jq -e '.log_state=="ok" and (.log_lines|join(" ")|contains("other.one.example"))' "$box/json" >/dev/null
rm "$box/traffic/log/d2kc.log" "$box/traffic/log/d2kd.log"
if [ "$(uname -s)" = Linux ]; then ln -s "$FSR_CONF" "$box/traffic/log/d2kc.log"; fi
cgi GET 'd2k_issue_report&format=rows'
jq -e '.log_state=="missing" and .log_lines==[]' "$box/json" >/dev/null
echo 'PASS: OpenWrt D2K report logs, sanitized Markdown and scoped rows'
rm "$FSR_ETC/d2k_fallback.tsv"
echo 'PASS: single-domain and full D2K reports stay separate'
sh "$FSR_BIN/fsr" status > "$box/status"
grep -Fq 'D2K       : running (release-01)' "$box/status"
rm "$FSR_RUN/processes"
echo '{"busy":"installing","latest":{"release_id":"release-02"}}' > "$box/d2k/state/update.json"
cgi GET status
jq -e '.d2k | .present and .live and .controllable and .mode=="apply" and .version=="release-01" and .update.busy=="installing"' "$box/json" >/dev/null
cgi POST d2k_start
expect_failure 409
jq -e '.code=="updater_busy"' "$box/json" >/dev/null
cgi POST d2k_update_check
jq -e '.ok and .update.busy=="installing"' "$box/json" >/dev/null
[ ! -e "$FSR_RUN/checked" ]
echo '{"current":"release-01"}' > "$box/d2k/state/update.json"
mkdir "$FSR_RUN/update.lock"
cgi POST d2k_update_check
jq -e '.ok and .update.current=="release-01"' "$box/json" >/dev/null
[ ! -e "$FSR_RUN/checked" ]
rmdir "$FSR_RUN/update.lock"
cgi POST d2k_update_check
[ ! -d "$FSR_RUN/update.lock" ]
jq -e '.ok and .version=="release-01"' "$box/json" >/dev/null
[ "$(cat "$FSR_RUN/checked")" = checked ]
echo 'PASS: CLI, selfcheck, apk D2K version and non-competing service update check'
bearer=""
cgi POST d2k_stop
expect_failure 403
bearer="Bearer fixture-token"
[ ! -e "$FSR_RUN/service" ]
for request in 'd2k_start {}' 'd2k_stop {}' 'd2k_restart {}' 'd2k_clear_found {}' \
    'toggle {"module":"d2k","enable":1}' 'service_restart {"service":"d2kd"}' \
    'set_tg_backend {"backend":"d2ktg"}' 'd2k_update_install {}'; do
  cgi POST "${request%% *}" "${request#* }"
  confirm_change
done
for tick in 1 2 3; do [ -d "$FSR_RUN/update.lock" ] || break; sleep 1; done
[ ! -d "$FSR_RUN/update.lock" ]
grep -q 'TG_BACKEND="d2ktg"' "$FSR_CONF"
printf 'start\nstop\nrestart\nclear-found\nstart\nrestart\nupdate-install\n' > "$box/expected"
cmp "$box/expected" "$FSR_RUN/service"
cp "$service" "$box/bridge/S99d2k"
echo '# D2K-owned OpenWrt boot bridge v1' >> "$service"
cgi POST d2k_restart
confirm_change
[ "$(tail -n 1 "$FSR_RUN/service")" = engine-restart ]
touch "$FSR_RUN/failed"
cgi POST d2k_restart
expect_failure 502
jq -e '.code=="d2k_failed"' "$box/json" >/dev/null
[ "$(cat "$box/d2k/config")" = 'MODE=apply' ]
echo 'PASS: OpenWrt D2K service, boot bridge, controls, CSRF, rollback, external config isolation'
