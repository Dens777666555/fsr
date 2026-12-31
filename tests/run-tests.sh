#!/bin/sh
# FSR POSIX unit & security test suite
set -eu

PASS=0
FAIL=0
ROOT_DIR="$(CDPATH= cd -- "$(dirname "$0")/.." && pwd)"
TMP_TEST="$(mktemp -d "${TMPDIR:-/tmp}/fsr-test.XXXXXX")"
trap 'rm -rf "$TMP_TEST"' 0

ok()   { PASS=$((PASS + 1)); printf '[PASS] %s\n' "$1"; }
fail() { FAIL=$((FAIL + 1)); printf '[FAIL] %s\n' "$1" >&2; }

# 1. Syntax check across all shell scripts
SYN_OK=1
for f in "$ROOT_DIR"/install.sh "$ROOT_DIR"/uninstall.sh "$ROOT_DIR"/bin/fsr \
         "$ROOT_DIR"/etc/init.d/S96fsr "$ROOT_DIR"/etc/init.d/S97usque "$ROOT_DIR"/etc/ndm/*.sh "$ROOT_DIR"/etc/init.d/fsr.openwrt "$ROOT_DIR"/scripts/*.sh \
         "$ROOT_DIR"/www/cgi-bin/api.cgi; do
  if ! sh -n "$f" 2>/dev/null; then
    fail "sh -n failed: $f"
    SYN_OK=0
  fi
done
[ "$SYN_OK" = "1" ] && ok "All shell scripts pass sh -n"

# 2. Load lib.sh with isolated temp directories
export FSR_ETC="$TMP_TEST/etc"
export FSR_CONF="$FSR_ETC/fsr.conf"
export FSR_PRESETS="$FSR_ETC/presets"
export FSR_BACKUP="$FSR_ETC/backups"
export FSR_LOG="$TMP_TEST/fsr.log"
export FSR_RUN="$TMP_TEST/run"
mkdir -p "$FSR_ETC" "$FSR_PRESETS" "$FSR_BACKUP"

# shellcheck source=../scripts/lib.sh
TEST_JQ="$(command -v jq)"
TEST_BUSYBOX="$(command -v busybox || true)"
TEST_HEXDUMP="$(command -v hexdump || true)"
FSR_LIB="$ROOT_DIR/scripts/lib.sh"
. "$FSR_LIB"

# Report logs are sampled on demand, never by the periodic status action.
if (
  . "$ROOT_DIR/scripts/d2k-report.sh"
  logs="$TMP_TEST/d2k-logs"
  mkdir "$logs" || exit 1
  if fsr_d2k_excerpt site.example "$logs"; then exit 1; else [ "$?" = 2 ] || exit 1; fi
  cat > "$logs/d2kc.log" <<'CONTROLLER'
12:34:51 замер id=42 pass=0 fail=3 TCP
12:34:53 итог поиска: search=42 target=SITE.example protocol=quic outcome=inconclusive
12:34:54 по sub.site.example план 3 search=420 unrelated
12:34:55 DNS pilot SYN timeout site.example 192.168.3.4 10.1.2.3 172.16.0.1 172.31.1.9
12:34:56 site.example план tcp16 203.0.113.17:443 AA:bb:cc:DE:0a:0f 00-11-22-33-44-55
12:34:57 site.example QUIC fd00::1 api_token=PRIVATE1
12:34:58 по site.example план 1 password="PRIVATE2" other=PRIVATE
12:34:59 по good.example план 1 search=99
12:35:00 итог поиска: search=99 target=good.example outcome=probe-confirmed
12:35:01 Итог поиска: search=91 target=monkey.example session_id=PRIVATE7
CONTROLLER
  cat > "$logs/d2kd.log" <<'DATAPATH'
12:34:52 QUIC search=42 retry
12:34:54 search=420 unrelated
12:34:56 timeout search=42 bearer PRIVATE3
12:34:59 tcp16 site.example Authorization: Basic PRIVATE4
12:35:01 site.example tcp16 private_key = PRIVATE5
12:35:02 сайт: site.example cookie: PRIVATE6
12:35:03 timeout no-site.example
12:35:04 собственные планы семейства не подтвердились
DATAPATH
  fsr_d2k_excerpt site.example "$logs" > "$logs/one" || exit 1
  for expected in '[d2kc.log] 12:34:51 замер id=42 pass=0 fail=3' '[d2kd.log] 12:34:52 QUIC search=42' \
                  'итог поиска:' 'DNS pilot' 'план' 'tcp16' '[ip]' '[mac]' '[redacted]'; do
    grep -Fq "$expected" "$logs/one" || exit 1
  done
  if grep -Ei 'PRIVATE|unrelated|sub[.]|no-site|good[.]|семейства|192[.]168|10[.]1|172[.]|203[.]|fd00|aa:bb|00-11' "$logs/one"; then exit 1; fi
  [ -z "$(fsr_d2k_excerpt none.example "$logs")" ] || exit 1
  fsr_d2k_excerpt "" "$logs" > "$logs/all" &&
    grep -Fq 'собственные планы семейства' "$logs/all" &&
    grep -Fq 'target=monkey.example' "$logs/all" &&
    grep -Fq 'sub.site.example' "$logs/all" && ! grep -Eq 'PRIVATE|good.example' "$logs/all"
); then ok "D2K excerpts join exact searches across logs and remove addresses and credentials"; else fail "D2K report isolation"; fi

if (
  . "$ROOT_DIR/scripts/d2k-report.sh"
  logs="$TMP_TEST/d2k-rolling"
  mkdir "$logs" || exit 1
  awk 'BEGIN {for(i=0;i<80;i++) print "site.example timeout event=" i}' > "$logs/d2kc.log"
  fsr_d2k_excerpt site.example "$logs" > "$logs/one" && fsr_d2k_excerpt "" "$logs" > "$logs/all" || exit 1
  [ "$(wc -l < "$logs/one")" -eq 24 ] && [ "$(wc -l < "$logs/all")" -eq 28 ] &&
    head -n 1 "$logs/one" | grep -q 'event=56$' && tail -n 1 "$logs/all" | grep -q 'event=79$' || exit 1
  awk 'BEGIN {s="очень длинная запись ";for(i=0;i<5;i++)s=s s; for(i=0;i<140;i++) print "site.example timeout " i " " s}' > "$logs/d2kc.log"
  fsr_d2k_excerpt "" "$logs" > "$logs/many" &&
    [ "$(wc -l < "$logs/many")" -eq 28 ] &&
    [ "$(wc -c < "$logs/many")" -le 3584 ] && grep -q 'timeout 139 ' "$logs/many"
); then ok "D2K excerpts retain the latest 24/28 entries within a byte limit"; else fail "D2K report size"; fi

if (
  . "$ROOT_DIR/scripts/opera-routes.sh"
  FSR_RUN="$TMP_TEST/ttl"; FSR_PRESETS="$FSR_RUN"
  mkdir "$FSR_RUN"
  echo store.supercell.com > "$FSR_PRESETS/geo_exit.list"
  EXTERNAL_DNS_IP=127.0.0.1
  date() { printf '%s\n' "$tick"; }
  fsr_dns_run() { printf 'Name: %s\nAddress: %s\n' "$2" "$ip"; }
  tick=100; ip=93.184.216.34
  fsr_geo_refresh || exit 1
  tick=159; ip=93.184.216.35
  fsr_geo_refresh && grep -qx 'store.supercell.com 93.184.216.34' "$FSR_RUN/geo-resolved" || exit 1
  tick=160
  fsr_geo_refresh && grep -qx 'store.supercell.com 93.184.216.35' "$FSR_RUN/geo-resolved"
); then ok "Opera geo cache hits at 59s and expires at 60s"; else fail "Opera geo cache TTL"; fi

if (
  . "$ROOT_DIR/scripts/opera-routes.sh"
  FSR_RUN="$TMP_TEST/last-good"; FSR_PRESETS="$FSR_RUN"
  mkdir "$FSR_RUN"
  EXTERNAL_DNS_IP=127.0.0.1; USQUE_ENDPOINT=162.159.198.1
  date() { printf '%s\n' "$tick"; }
  fsr_dns_run() {
    case "$2:$tick" in
      old.example:100) printf 'Name: old.example\nAddress: 93.184.216.31\nAddress: 93.184.216.32\n' ;;
      old.example:160) printf 'Name: old.example\nAddress: 93.184.216.39\n'; return 124 ;;
      old.example:220) printf 'Name: old.example\nAddress: 127.0.0.1\n' ;;
      old.example:280) printf 'Name: old.example\nAddress: 93.184.216.38\n' ;;
      fast.example:100|gone.example:100) printf 'Name: %s\nAddress: 93.184.216.33\n' "$2" ;;
      fast.example:*) printf 'Name: fast.example\nAddress: 93.184.216.34\n' ;;
      *) return 1 ;;
    esac
  }
  list="$FSR_PRESETS/geo_exit.list"; cache="$FSR_RUN/geo-resolved"
  printf '%s\n' old.example fast.example gone.example > "$list"
  tick=100; fsr_geo_refresh || exit 1
  printf '%s\n' old.example fast.example new.example > "$list"
  [ -z "$(fsr_geo_last_good old.example)" ] || exit 1
  for tick in 160 165 220; do
    fsr_geo_refresh || exit 1
    [ "$(fsr_geo_last_good old.example)" = 100 ] &&
      [ -z "$(fsr_geo_last_good fast.example)" ] && [ -z "$(fsr_geo_last_good gone.example)" ] || exit 1
    grep -qx 'old.example 93.184.216.31' "$cache" &&
      grep -qx 'old.example 93.184.216.32' "$cache" &&
      grep -qx 'fast.example 93.184.216.34' "$cache" || exit 1
    if grep -Eq '^(gone|new)\.example ' "$cache"; then exit 1; fi
    [ "$(fsr_geo_addresses | sort | tr '\n' ' ')" = '93.184.216.31 93.184.216.32 93.184.216.34 ' ] || exit 1
  done
  tick=280; fsr_geo_refresh || exit 1
  [ -z "$(fsr_geo_last_good old.example)" ] && grep -qx '#dns old.example 280 0' "$cache" || exit 1
  grep -qx 'old.example 93.184.216.38' "$cache" || exit 1
  [ "$(grep -c '^old\.example ' "$cache")" = 1 ] || exit 1
  : > "$list"; fsr_geo_refresh && [ ! -e "$cache" ]
); then ok "Geo cache retains only active domains on DNS errors and replaces recovered IPs"; else fail "Geo cache DNS recovery"; fi

if (
  # Use the production pipeline. A non-zero timeout may still have stdout.
  sed -n '/^site_dns_ipv4() ($/,/^)/p' "$ROOT_DIR/www/cgi-bin/api.cgi" > "$TMP_TEST/probe-dns.sh"
  . "$TMP_TEST/probe-dns.sh"
  fsr_dns_run() {
    [ "$1 $2 $3" = 'nslookup partial.example 127.0.0.1' ] || return 2
    printf 'Address: 127.0.0.1\nName: partial.example\nAddress: 93.184.216.32\nAddress: 93.184.216.31\n'
    return "$rc"
  }
  rc=0
  [ "$(site_dns_ipv4 partial.example 127.0.0.1 1)" = 93.184.216.31 ] || exit 1
  for rc in 1 124 137; do
    [ -z "$(site_dns_ipv4 partial.example 127.0.0.1 8)" ] || exit 1
  done
); then ok "CGI discards partial nslookup output on failure or timeout"; else fail "CGI partial lookup"; fi

if (
  SMARTDNS_PORT=5354
  dig() { :; }
  fsr_dns_run() {
    [ "$1 $2 $3 $4 $5" = 'dig -r @127.0.0.1 -p 5354' ] || return 2
    printf '%s\n' "$answer"
  }
  for answer in '' 'Address: 127.0.0.1#5354' 999.999.999.999 0.0.0.0; do
    if fsr_smartdns_answer; then exit 1; fi
  done
  answer=93.184.216.34
  fsr_smartdns_answer
); then ok "SmartDNS needs a real A answer on the configured loopback port"; else fail "DNS answer"; fi

# A stripped Entware nslookup has no -port. Exercise a binary TCP exchange
# without depending on the host's dig, socat, resolver or Internet access.
if (
  SMARTDNS_PORT=15554
  FSR_RUN="$TMP_TEST/entware"
  mkdir "$FSR_RUN" || exit 1
  printf '\000\035FS\001\000\000\001\000\000\000\000\000\000\007example\003com\000\000\001\000\001' > "$FSR_RUN/question"
  host_path=$PATH
  PATH="$FSR_RUN"
  awk() { PATH="$host_path" command awk "$@"; }
  rm() { PATH="$host_path" command rm "$@"; }
  mktemp() { PATH="$host_path" command mktemp "$@"; }
  grep() { PATH="$host_path" command grep "$@"; }
  hexdump() {
    # Standalone ash may report the bare applet name from command -v.
    # Avoid calling this wrapper recursively on such BusyBox builds.
    if [ -n "$TEST_BUSYBOX" ]; then PATH="$host_path" command "$TEST_BUSYBOX" hexdump "$@"
    elif [ -n "$TEST_HEXDUMP" ]; then PATH="$host_path" command hexdump "$@"
    else PATH="$host_path" command od -An -v -tu1 "$4"; fi
  }
  fsr_dns_run() { PATH="$host_path" "$@"; }
  # Minimal nc needs the input pipe held open after the request.
  sleep() { [ "$1" = 2 ] && : > "$FSR_RUN/hold"; }
  nslookup() {
    [ "$*" = "-type=A -port=15554 example.com. 127.0.0.1" ] || return 2
    case "$sample" in
      timeout) echo "connection timed out" >&2 ;;
      valid) echo "nslookup: invalid option -- 'p'" >&2 ;;
      *) echo "BusyBox v1.38.0" >&2; echo "Usage: nslookup HOST [SERVER]" >&2 ;;
    esac
    return 1
  }
  nc() {
    [ "$*" = "127.0.0.1 15554" ] || return 2
    cat > "$FSR_RUN/sent" && cmp "$FSR_RUN/sent" "$FSR_RUN/question" || return 3
    printf '\000\055'
    if [ "$sample" = wrong_id ]; then printf XX; else printf FS; fi
    if [ "$sample" = nxdomain ]; then printf '\201\203'; else printf '\201\200'; fi
    printf '\000\001\000\001\000\000\000\000\007example\003com\000\000\001\000\001'
    if [ "$sample" = wrong_owner ]; then printf '\300\015'; else printf '\300\014'; fi
    if [ "$sample" = aaaa ]; then printf '\000\034'; else printf '\000\001'; fi
    printf '\000\001\000\000\000\074\000\004'
    case "$sample" in
      local) printf '\177\000\000\001' ;;
      short) printf '\135\270' ;;
      *) printf '\135\270\330\042' ;;
    esac
    [ "$sample" != error ]
  }
  sample=timeout
  if fsr_smartdns_answer || [ -e "$FSR_RUN/sent" ]; then exit 1; fi
  for sample in wrong_id wrong_owner short aaaa nxdomain local error; do
    rm -f "$FSR_RUN/sent"
    if fsr_smartdns_answer || [ ! -s "$FSR_RUN/sent" ]; then exit 1; fi
  done
  for sample in usage valid; do
    rm -f "$FSR_RUN/hold"
    fsr_smartdns_answer && [ -f "$FSR_RUN/hold" ] || exit 1
  done
); then ok "BusyBox nslookup syntax fallback verifies a bounded local TCP A reply"; else fail "Entware DNS fallback"; fi

# 3. Command injection safety + inline comments in fsr_load_conf
PWN_MARKER="$TMP_TEST/pwned"
cat > "$FSR_CONF" <<EOF
PROFILE="standard"   # lite | standard | full
TG_BACKEND="usque"   # usque | d2ktg
EXTERNAL_DNS_IP="\$(touch $PWN_MARKER)"
ROGUE_KEY="evil"
USQUE_TRANSPORT="h2" # auto | h3 | h2
EOF
fsr_load_conf
if [ ! -e "$PWN_MARKER" ]; then
  ok "fsr_load_conf does NOT execute command substitution"
else
  fail "Command injection executed via fsr.conf!"
fi

if [ "$PROFILE" = "standard" ] && [ "$TG_BACKEND" = "usque" ] && [ "$USQUE_TRANSPORT" = "h2" ]; then
  ok "fsr_load_conf strips inline comments and loads valid keys cleanly"
else
  fail "fsr_load_conf inline comment bug (PROFILE=$PROFILE, TG=$TG_BACKEND, TR=$USQUE_TRANSPORT)"
fi

if [ -z "${ROGUE_KEY:-}" ]; then
  ok "fsr_load_conf ignores non-allowlisted keys"
else
  fail "fsr_load_conf loaded unknown key ROGUE_KEY"
fi

# 4. fsr_set_conf rejects unknown keys and strips dangerous chars
if fsr_set_conf UNKNOWN_EVIL "1" 2>/dev/null; then
  fail "fsr_set_conf accepted non-allowlisted key"
else
  ok "fsr_set_conf rejects non-allowlisted keys"
fi

fsr_set_conf EXTERNAL_DNS_IP '192.168.1.84;rm -rf /'
fsr_load_conf
case "$EXTERNAL_DNS_IP" in
  *";"*|*" "*) fail "fsr_set_conf did not sanitize value: $EXTERNAL_DNS_IP" ;;
  *) ok "fsr_set_conf sanitizes shell metacharacters ($EXTERNAL_DNS_IP)" ;;
esac

# 5. IPv4 / CIDR validation
if fsr_valid_ipv4_or_cidr "192.168.1.84" && fsr_valid_ipv4_or_cidr "10.0.0.0/8" \
   && ! fsr_valid_ipv4_or_cidr "999.1.1.1" && ! fsr_valid_ipv4_or_cidr "1.2.3.4/33" \
   && ! fsr_valid_ipv4_or_cidr "1.2.3.4;id"; then
  ok "fsr_valid_ipv4_or_cidr validates IPv4/CIDR accurately"
else
  fail "fsr_valid_ipv4_or_cidr validation mismatch"
fi

# 6. Dynamic CSRF token generation
TOK="$(fsr_ensure_csrf_token)"
if [ "${#TOK}" -ge 16 ]; then
  ok "fsr_ensure_csrf_token generates random token (len=${#TOK})"
else
  fail "fsr_ensure_csrf_token returned short/empty token"
fi

# 7. rollback.sh path traversal guard
if sh "$ROOT_DIR/scripts/rollback.sh" "../../etc" >/dev/null 2>&1; then
  fail "rollback.sh allowed path traversal!"
else
  ok "rollback.sh blocks path traversal (../../etc)"
fi

# 8. rollback-arm.sh token binding + preserves earliest checkpoint on chained arms
ARM_TOK1="$(FSR_LIB="$ROOT_DIR/scripts/lib.sh" sh "$ROOT_DIR/scripts/rollback-arm.sh" arm "cp-first" 30)"
ARM_TOK2="$(FSR_LIB="$ROOT_DIR/scripts/lib.sh" sh "$ROOT_DIR/scripts/rollback-arm.sh" arm "cp-second" 30)"
ARM_ST="$(FSR_LIB="$ROOT_DIR/scripts/lib.sh" sh "$ROOT_DIR/scripts/rollback-arm.sh" status)"
case "$ARM_ST" in
  *"cp-first"*) ok "rollback-arm.sh preserves earliest checkpoint on chained changes" ;;
  *) fail "rollback-arm.sh overwrote earliest checkpoint: $ARM_ST" ;;
esac
if FSR_LIB="$ROOT_DIR/scripts/lib.sh" sh "$ROOT_DIR/scripts/rollback-arm.sh" confirm "wrong-token" >/dev/null 2>&1; then
  fail "rollback-arm.sh accepted wrong confirm token!"
elif FSR_LIB="$ROOT_DIR/scripts/lib.sh" sh "$ROOT_DIR/scripts/rollback-arm.sh" confirm "$ARM_TOK1" >/dev/null 2>&1; then
  fail "rollback-arm.sh accepted superseded token!"
elif FSR_LIB="$ROOT_DIR/scripts/lib.sh" sh "$ROOT_DIR/scripts/rollback-arm.sh" confirm "$ARM_TOK2" >/dev/null 2>&1; then
  ok "rollback-arm.sh enforces token-bound confirm"
else
  fail "rollback-arm.sh rejected valid confirm token"
fi

# 9. TCPMSS rule has fsr-masque comment tag
if grep -q 'TCPMSS --set-mss 1240 -m comment --comment "fsr-masque"' "$ROOT_DIR/scripts/routes-sync.sh"; then
  ok "routes-sync.sh tags TCPMSS rule with fsr-masque comment"
else
  fail "routes-sync.sh missing fsr-masque comment on TCPMSS rule"
fi

# 10. IPv6 sanitizer (mawk/gawk/BusyBox safe) preserves HH:MM:SS and masks full/compressed IPv6 without leaving prefix
SAN_OUT="$(printf '2026-12-26 23:58:10 OK 2001:db8:85a3::8a2e:370:7334 and 2001:0db8:85a3:0000:0000:8a2e:0370:7334\n' | awk '
  {
    line=$0;
    gsub(/[0-9A-Fa-f:]*::[0-9A-Fa-f:]*/, "<IPv6>", line);
    gsub(/[0-9A-Fa-f]+:[0-9A-Fa-f]+:[0-9A-Fa-f]+:[0-9A-Fa-f:]+/, "<IPv6>", line);
    print line;
  }
')"
case "$SAN_OUT" in
  "2026-12-26 23:58:10 OK <IPv6> and <IPv6>") ok "IPv6 sanitizer (mawk-safe) preserves HH:MM:SS and fully masks IPv6" ;;
  *) fail "IPv6 sanitizer regression: $SAN_OUT" ;;
esac

# 11. Check no hardcoded static X-FSR-Token: 1 in api.cgi auth check
if grep -q 'HTTP_X_FSR_TOKEN:-}" != "1"' "$ROOT_DIR/www/cgi-bin/api.cgi"; then
  fail "api.cgi still has static X-FSR-Token == 1 check"
else
  ok "api.cgi uses dynamic CSRF token validation"
fi

# 12. Two auto-checkpoints within the same second MUST get distinct directories
CP1="$(fsr_auto_checkpoint "first")"
CP2="$(fsr_auto_checkpoint "second")"
if [ -n "$CP1" ] && [ -n "$CP2" ] && [ "$CP1" != "$CP2" ] && [ -d "$FSR_BACKUP/$CP1" ] && [ -d "$FSR_BACKUP/$CP2" ]; then
  ok "fsr_auto_checkpoint produces unique directories within same second ($CP1 vs $CP2)"
else
  fail "fsr_auto_checkpoint collision: CP1=$CP1 CP2=$CP2"
fi

# 13. rollback.sh never touches foreign /opt/etc/smartdns
if grep -q '/opt/etc/smartdns' "$ROOT_DIR/scripts/rollback.sh"; then
  fail "rollback.sh still references foreign /opt/etc/smartdns"
else
  ok "rollback.sh is isolated from foreign /opt/etc/smartdns"
fi

# 14. S96fsr manages isolated SmartDNS lifecycle on start/stop
if grep -q 'smartdns-sync.sh apply' "$ROOT_DIR/etc/init.d/S96fsr" && grep -q 'smartdns-sync.sh stop' "$ROOT_DIR/etc/init.d/S96fsr"; then
  ok "S96fsr starts/stops isolated SmartDNS on boot/shutdown"
else
  fail "S96fsr missing smartdns-sync.sh lifecycle hooks"
fi

# Test the shipped generator without starting a daemon or inspecting host sockets.
if (
  FSR_ETC="$TMP_TEST/ai"; FSR_CONF="$FSR_ETC/fsr.conf"; FSR_RUN="$FSR_ETC/run"
  SD_CONF="$FSR_ETC/smartdns.conf"; SD_PORT=5354
  mkdir -p "$FSR_RUN"
  sed -n '/^provider_doh_url() {/,/^start_fsr_smartdns() {/p' "$ROOT_DIR/scripts/smartdns-sync.sh" |
    sed '$d' > "$FSR_ETC/generator.sh"
  . "$FSR_ETC/generator.sh"
  for pair in comss:dns.comss.one dns-ai:dns.dns-ai.ru geohide-eu:eu.geohide.ru \
              astracat:dns.astracat.ru magicdns:dns.magicdns.ru dagami:dns.dagami.ru; do
    printf 'SMARTDNS_AI_ENABLED=1\nSMARTDNS_AI_PROVIDER=%s\nSMARTDNS_DOH_ENABLED=1\nSMARTDNS_GAMING_ENABLED=1\n' "${pair%%:*}" > "$FSR_CONF"
    fsr_load_conf
    SD_ADDR=192.168.4.1
    generate_conf || exit 1
    [ "$(grep -c '^bind' "$SD_CONF")" = 4 ] || exit 1
    for directive in bind bind-tcp; do
      grep -Fxq "$directive 127.0.0.1:5354" "$SD_CONF" &&
        grep -Fxq "$directive 192.168.4.1:5354@$LAN_IFACE" "$SD_CONF" || exit 1
    done
    url="https://${pair#*:}/dns-query"
    [ "$(grep -F ' -group ai ' "$SD_CONF")" = "server-https $url -group ai -exclude-default-group" ] || exit 1
    grep -Fxq "server-https $url -group gaming -exclude-default-group" "$SD_CONF" || exit 1
    grep -Fxq 'nameserver /cloudflare-dns.com/bootstrap' "$SD_CONF" || exit 1
    grep -Fxq 'server 1.1.1.1 -group bootstrap -exclude-default-group' "$SD_CONF" || exit 1
    grep -Fxq 'server 9.9.9.9 -group bootstrap -exclude-default-group' "$SD_CONF" || exit 1
    grep -Fxq 'server-https https://cloudflare-dns.com/dns-query' "$SD_CONF" || exit 1
    grep -Fxq 'server-https https://dns.adguard-dns.com/dns-query' "$SD_CONF" || exit 1
    grep -Fxq 'server-tls common.dot.dns.yandex.net:853' "$SD_CONF" || exit 1
    grep -Fxq 'nameserver /dns.adguard-dns.com/bootstrap' "$SD_CONF" || exit 1
    grep -Fxq 'nameserver /common.dot.dns.yandex.net/bootstrap' "$SD_CONF" || exit 1
    if grep -Fq 'dns.quad9.net' "$SD_CONF"; then exit 1; fi
    grep -Fxq 'domain-rules /example.com/ -no-cache -no-serve-expired' "$SD_CONF" || exit 1
    if grep -Fq ' -group default' "$SD_CONF"; then exit 1; fi
    for dom in claude.ai claude.com anthropic.com antigravity.google cloudcode-pa.googleapis.com \
               daily-cloudcode-pa.googleapis.com chatgpt.com gemini.google.com; do
      grep -Fxq "nameserver /$dom/ai" "$SD_CONF" &&
        grep -Fxq "domain-rules /$dom/ -speed-check-mode none" "$SD_CONF" || exit 1
    done
  done
  printf 'SMARTDNS_AI_ENABLED=0\nSMARTDNS_DOH_ENABLED=0\nSMARTDNS_GAMING_ENABLED=1\n' > "$FSR_CONF"
  fsr_load_conf
  generate_conf && grep -Fxq 'nameserver /spotify.com/gaming' "$SD_CONF" &&
    ! grep -Eq '^(server-tls |server-https [^ ]+$)|/bootstrap$' "$SD_CONF" &&
    grep -Fxq 'server 1.1.1.1' "$SD_CONF" &&
    grep -Fxq 'server 9.9.9.9' "$SD_CONF" &&
    grep -Fxq 'server 77.88.8.8' "$SD_CONF" || exit 1
  if grep -Fq ' -group default' "$SD_CONF"; then exit 1; fi
  grep -Fxq 'domain-rules /example.com/ -no-cache -no-serve-expired' "$SD_CONF" &&
    ! grep -E ' -group ai |/ai$|-speed-check-mode ' "$SD_CONF"
); then ok "SmartDNS AI uses one selected provider, no speed tests, isolated gaming and bootstrap"; else fail "SmartDNS AI provider isolation"; fi

if (
  . "$ROOT_DIR/scripts/dns-lan.sh"
  SD_ADDR=192.168.4.1
  SMARTDNS_DOH_ENABLED=1
  fsr_smartdns_state() { echo "$ownership"; }
  fsr_smartdns_answer() { probes=$((probes+1)); [ "$probes" -eq "$ready" ]; }
  sleep() { pauses=$((pauses+$1)); }
  dns_managed() { [ "$redirected" = 1 ]; }
  ownership=owned redirected=0 ready=4 probes=0 pauses=0
  dns_healthy startup && [ "$probes $pauses" = "4 7" ] || exit 1
  ready=99 probes=0 pauses=0
  if dns_healthy startup; then exit 1; fi
  [ "$probes $pauses" = "4 7" ] || exit 1
  # Routine watchdog checks, live redirects and non-DoH probes never retry.
  probes=0 pauses=0
  if dns_healthy; then exit 1; fi
  redirected=1
  if dns_healthy startup; then exit 1; fi
  redirected=0 SMARTDNS_DOH_ENABLED=0
  if dns_healthy startup; then exit 1; fi
  SMARTDNS_DOH_ENABLED=1 ownership=foreign
  if dns_healthy startup; then exit 1; fi
  [ "$probes $pauses" = "3 0" ]
); then ok "Bounded DoH bootstrap only before redirect, no delay to Fail-Open"; else fail "SmartDNS startup"; fi

# A loopback-only or wildcard listener must never arm LAN capture. Check
# the words from /proc/net on both little- and big-endian routers.
if (
  sim="$TMP_TEST/lan-proc"
  mkdir -p "$sim/net" || exit 1
  sed -n '/^fsr_smartdns_state() (/,/^)/p' "$ROOT_DIR/scripts/lib.sh" |
    sed 's|/proc/|$sim/|g' > "$sim/state"
  . "$sim/state"
  fsr_pid_running() { _fsr_pid=232; }
  ls() { printf 'socket:[%s]\n' 101 102 103 104 105; }
  SMARTDNS_PORT=5354
  for words in 0100007F:0104A8C0 7F000001:C0A80401; do
    lo="${words%:*}"; lan="${words#*:}"
    printf '0: %s:14EA - 07 - - - - - 101\n1: %s:14EA - 07 - - - - - 102\n' "$lo" "$lan" > "$sim/net/udp"
    printf '0: %s:14EA - 0A - - - - - 103\n' "$lo" > "$sim/net/tcp"
    [ "$(fsr_smartdns_state 192.168.4.1)" = partial ] || exit 1
    printf '1: %s:14EA - 0A - - - - - 104\n' "$lan" >> "$sim/net/tcp"
    [ "$(fsr_smartdns_state 192.168.4.1)" = owned ] || exit 1
    [ "$(fsr_smartdns_state 192.168.4.2)" = partial ] || exit 1
    printf '2: 00000000:14EA - 07 - - - - - 105\n' >> "$sim/net/udp"
    [ "$(fsr_smartdns_state 192.168.4.1)" = partial ] || exit 1
    printf '3: 00000000:14EA - 07 - - - - - 999\n' >> "$sim/net/udp"
    [ "$(fsr_smartdns_state 192.168.4.1)" = foreign ] || exit 1
  done
  [ "$(SMARTDNS_PORT=53 fsr_smartdns_port)" = 5354 ]
); then ok "LAN DNS requires owned IPv4 UDP/TCP pairs on loopback and LAN (both byte orders)"; else fail "LAN DNS socket ownership"; fi

if (
  FSR_PRESETS="$TMP_TEST/lan-lists"
  mkdir "$FSR_PRESETS" || exit 1
  . "$ROOT_DIR/scripts/dns-lan.sh"
  MOD_SMARTDNS=1
  for SMARTDNS_MODE in external standby system; do if dns_local_enabled; then exit 1; fi; done
  SMARTDNS_MODE=local
  dns_local_enabled || exit 1
  MOD_SMARTDNS=0
  if dns_local_enabled; then exit 1; fi
  fsr_detect_lan_ip() { echo 192.168.4.1; }
  USQUE_IFACE=usque0
  for LAN_IFACE in wan pppoe-wan lo usque0 opera0 'br0;'; do
    if dns_lan_address >/dev/null; then exit 1; fi
  done
  LAN_IFACE=br0
  [ "$(dns_lan_address)" = 192.168.4.1 ] || exit 1
  list="$FSR_PRESETS/exclude_clients.list"
  printf '192.168.4.3 # client\n192.168.4.3\n192.168.5.0/24\n' > "$list"
  [ "$(dns_exclusions)" = "$(printf '192.168.4.3\n192.168.5.0/24')" ] || exit 1
  for bad in '0.0.0.0/0' '001.2.3.4' '192.168.0.1;flush' 'lan' '1.2.3.256' '1.2.3.4/33'; do
    echo "$bad" > "$list"
    if dns_exclusions >/dev/null; then exit 1; fi
  done
  :
); then ok "LAN DNS ignores external/system modes and rejects unsafe interfaces and exclusions"; else fail "LAN DNS gate"; fi

if (
  . "$ROOT_DIR/scripts/dnsmasq.sh"
  uci() {
    [ "$*" = '-q -N export dhcp' ] || return 1
    printf '%s\n' "config dnsmasq 'first'" " option noresolv '0'" " list server '8.8.8.8#53'" \
      " list server '/zone/2001:db8::2'" "$extra" "config dnsmasq" " list server 'other'"
    return "$result"
  }
  extra=""; result=0
  [ "$(dnsmasq_read)" = "$(printf '%s\n' "dnsmasq 'first'" 'option noresolv 0' 'list server 8.8.8.8#53' 'list server /zone/2001:db8::2')" ] || exit 1
  extra=" list server 'two words'"
  if dnsmasq_read >/dev/null; then exit 1; fi
  extra=""; result=1
  if dnsmasq_read >/dev/null; then exit 1; fi
  :
); then ok "dnsmasq snapshot keeps ordered lists, ignores other instances and refuses a truncated export"; else fail "dnsmasq snapshot"; fi

# 15. Selection must skip both occupied tables and dangling rules.
if (
  ip() {
    case "$*" in
      'rule show') echo '1510: from all lookup 198' ;;
      'route show table 199') echo 'default via 192.0.2.1' ;;
      'route show table 197') echo 'default dev usque0' ;;
      'route show table '*) [ "$full" = 0 ] || echo 'default dev wan' ;;
      *) return 1 ;;
    esac
  }
  for FSR_PLATFORM in openwrt keenetic_entware; do
    full=0
    [ "$(fsr_choose_route_table)" = 196 ] || exit 1
    full=1
    if fsr_choose_route_table; then exit 1; fi
  done
  ledger="$TMP_TEST/routes.applied"
  printf '%s\n' 'default usque0 19900 199' '1500 192.0.2.0/24 198.51.100.8/32 199' > "$ledger"
  rule='1500: from 192.0.2.0/24 to 198.51.100.8 lookup 199'
  ip() { echo "default dev usque0 scope link metric $metric"; }
  metric=19900
  fsr_table_free 199 "$rule" "$ledger" || exit 1
  if fsr_table_free 199 "$rule" || fsr_table_free 199 "$rule
1200: from all lookup 199" "$ledger"; then exit 1; fi
  metric=202
  if fsr_table_free 199 "$rule" "$ledger"; then exit 1; fi
  ip() { return 1; }
  if fsr_choose_route_table; then exit 1; fi
  exit 0
); then ok "Both platforms skip routes and dangling policy rules and reject failed inventory"; else fail "Route table selection"; fi

# 16. fsr_auto_checkpoint fails cleanly when backup dir is unwritable
_OLD_BK="$FSR_BACKUP"
FSR_BACKUP="/dev/null/cannot_create_backup"
if _bad_cp="$(fsr_auto_checkpoint "fail-test" 2>/dev/null)" && [ -n "$_bad_cp" ]; then
  fail "fsr_auto_checkpoint returned fake id on unwritable disk: $_bad_cp"
else
  ok "fsr_auto_checkpoint returns error on unwritable backup directory"
fi
FSR_BACKUP="$_OLD_BK"

# 17. routes-sync.sh checks fw_up exit code and api.cgi uses require_checkpoint_and_arm
if grep -q 'fw_up || RULE_ERR=1' "$ROOT_DIR/scripts/routes-sync.sh" && grep -q 'require_checkpoint_and_arm' "$ROOT_DIR/www/cgi-bin/api.cgi"; then
  ok "routes-sync.sh verifies fw_up and api.cgi enforces require_checkpoint_and_arm"
else
  fail "Missing fw_up check or require_checkpoint_and_arm enforcement"
fi

# 18. Platform inventory uses only fixtures. OpenWrt takes priority on hybrid hosts.
PLATFORM_ROOT="$TMP_TEST/router"
mkdir -p "$PLATFORM_ROOT/opt/bin" "$PLATFORM_ROOT/etc" "$PLATFORM_ROOT/tmp/resolv.conf.d"
printf '#!/bin/sh\nexit 0\n' > "$PLATFORM_ROOT/opt/bin/opkg"
chmod +x "$PLATFORM_ROOT/opt/bin/opkg"
reset_paths() {
  unset FSR_ETC FSR_SHARE FSR_BIN FSR_CONF FSR_WWW FSR_PID FSR_PRESETS FSR_BACKUP FSR_SCRIPTS
}
if (
  reset_paths
  fsr_platform_init "$(fsr_detect_platform "$PLATFORM_ROOT")"
  [ "$FSR_PLATFORM:$FSR_ETC:$FSR_WWW:$FSR_BIN" = keenetic_entware:/opt/etc/fsr:/opt/share/fsr/www:/opt/bin ] || exit 1
  [ "$(fsr_detect_lan_iface)" = br0 ] && [ "$FSR_HTTPD" = lighttpd ] || exit 1
  ndmc() {
    case "$2" in
      'show ip hotspot') printf 'host:\n ip: 192.168.1.7\n mac: 02:00:00:00:00:07\n name: TV Box\n active: yes\n' ;;
      'show dns-proxy') printf 'dns_server = 192.168.1.2\n' ;;
      *) return 1 ;;
    esac
  }
  [ "$(fsr_detect_ext_dns)" = 192.168.1.2 ] || exit 1
  [ "$(fsr_list_lan_devices_tsv)" = "$(printf '192.168.1.7\tTV Box\t02:00:00:00:00:07\t1')" ]
); then ok "Keenetic paths, br0, ndmc devices and DNS"; else fail "Keenetic platform adapter"; fi

printf 'DISTRIB_RELEASE="24.10"\n' > "$PLATFORM_ROOT/etc/openwrt_release"
if (
  reset_paths
  fsr_platform_init "$(fsr_detect_platform "$PLATFORM_ROOT")"
  [ "$FSR_PLATFORM:$FSR_ETC:$FSR_SHARE:$FSR_WWW:$FSR_BIN" = openwrt:/etc/fsr:/usr/share/fsr:/usr/share/fsr/www:/usr/bin ] || exit 1
  [ "$FSR_HTTPD:$FSR_INIT" = uhttpd:/etc/init.d/fsr ] || exit 1
  uci() {
    case "$3" in
      network.lan.device) echo "${DEVICE:-br-lan}" ;;
      network.wan.dns) echo "${SERVERS:-}" ;;
      *) return 1 ;;
    esac
  }
  DEVICE='bad/device'
  [ "$(fsr_detect_lan_iface)" = br-lan ] || exit 1
  DEVICE='br-home'
  LAN_IFACE="$(fsr_detect_lan_iface)"
  [ "$LAN_IFACE" = br-home ] || exit 1
  ip() {
    case "$*" in
      '-4 neigh show dev br-home')
        printf '10.0.0.5 lladdr 02:00:00:00:00:05 REACHABLE\n10.0.0.8 lladdr 02:00:00:00:00:08 STALE\n10.0.0.9 FAILED\n' ;;
      '-4 addr show br-home') echo 'inet 10.0.0.1/22 brd 10.0.3.255 scope global br-home' ;;
      '-4 route show dev br-home proto kernel scope link') echo '10.0.0.0/22 dev br-home proto kernel scope link' ;;
      *) return 1 ;;
    esac
  }
  [ "$(fsr_detect_lan_ip)" = 10.0.0.1 ] && [ "$(fsr_detect_lan_subnet)" = 10.0.0.0/22 ] || exit 1
  leases="$PLATFORM_ROOT/tmp/dhcp.leases"
  printf '0 02:00:00:00:00:05 10.0.0.5 tv *\n1 02:00:00:00:00:06 10.0.0.6 expired *\n' > "$leases"
  _expect="$(printf '10.0.0.5\ttv\t02:00:00:00:00:05\t1\n10.0.0.8\t10.0.0.8\t02:00:00:00:00:08\t0')"
  [ "$(fsr_list_lan_devices_tsv "$leases")" = "$_expect" ] || exit 1
  printf 'nameserver 127.0.0.1\nnameserver ::1\nnameserver 192.0.2.53\n' > "$PLATFORM_ROOT/tmp/resolv.conf.d/resolv.conf.auto"
  [ "$(fsr_detect_ext_dns "$PLATFORM_ROOT")" = 192.0.2.53 ] || exit 1
  SERVERS="0.0.0.0 300.1.2.3 10.0.0.2"
  [ "$(fsr_detect_ext_dns "$PLATFORM_ROOT")" = 10.0.0.2 ]
); then ok "OpenWrt priority, UCI, leases + neighbours, upstream DNS"; else fail "OpenWrt platform adapter"; fi

# 19. No downloads, no public listener, no signal sent for a stale PID.
if (
  FSR_BIN="$TMP_TEST/no-opera"
  FSR_CONF="$FSR_ETC/opera.conf"
  export FSR_BIN FSR_CONF
  printf 'OPERA_REGION="invalid"\nOPERA_ENABLED="yes"\n' > "$FSR_CONF"
  . "$ROOT_DIR/scripts/opera-proxy.sh"
  fsr_load_conf
  [ "$OPERA_ENABLED:$OPERA_REGION" = 0:EU ] || exit 1
  fsr_opera_status | grep -q '"installed":false,"enabled":0,"running":false.*127.0.0.1:18080' || exit 1
  rc=0
  (fsr_opera_main configure 1 XX) || rc=$?
  [ "$rc" = 2 ] || exit 1
  rc=0
  (fsr_opera_main configure 1 EU) || rc=$?
  [ "$rc" = 3 ] || exit 1
  [ ! -e "$FSR_BIN/opera-proxy" ] && [ ! -f "$FSR_RUN/opera-proxy.pid" ] || exit 1
  (fsr_opera_main configure 0 AM) || exit 1
  fsr_load_conf
  [ "$OPERA_ENABLED:$OPERA_REGION" = 0:AM ] || exit 1
  mkdir "$FSR_RUN/opera.lock"
  rc=0
  (fsr_opera_main configure 0 AS) || rc=$?
  rmdir "$FSR_RUN/opera.lock"
  [ "$rc" = 8 ] || exit 1
  kill() { touch "$TMP_TEST/signal"; return 1; }
  printf '%s\n' "$$" > "$FSR_RUN/opera-proxy.pid"
  printf 'stale EU /unrelated\n' > "$FSR_RUN/opera-proxy.owner"
  printf '%s\n' "$$" > "$FSR_RUN/opera-tun.pid"
  printf 'stale /unrelated\n' > "$FSR_RUN/opera-tun.owner"
  (fsr_opera_main stop) || exit 1
  [ ! -f "$FSR_RUN/opera-tun.pid" ] || exit 1
  [ ! -f "$FSR_RUN/opera-proxy.pid" ] && [ ! -f "$TMP_TEST/signal" ]
); then ok "Opera disabled by default, validated settings, lock, missing binary and stale PID"; else fail "Opera manager"; fi

# 20. Only public, verified WARP data survives in the trace cache.
if (
  trace_count="$TMP_TEST/trace-count"
  trace_mode=on
  fsr_warp_trace() {
    [ "$1" = fsrtest0 ] || return 1
    echo probe >> "$trace_count"
    printf 'ip=192.0.2.2\r\nwarp=%s\r\ncolo=FRA\r\nloc=DE\r\n' "$trace_mode"
  }
  fsr_warp_location fsrtest0 true || exit 1
  fsr_warp_location fsrtest0 true || exit 1
  [ "$USQUE_LOC:$USQUE_COLO" = DE:FRA ] && [ "$(wc -l < "$trace_count" | tr -d ' ')" = 1 ] || exit 1
  grep -q ' DE FRA on$' "$FSR_RUN/usque-loc" || exit 1
  if grep -q '192.0.2.2' "$FSR_RUN/usque-loc"; then exit 1; fi
  printf '1 fsrtest0:0 XX OLD\n' > "$FSR_RUN/usque-loc"
  trace_mode=off
  fsr_warp_location fsrtest0 true || exit 1
  fsr_warp_location fsrtest0 true || exit 1
  [ -z "$USQUE_LOC$USQUE_COLO" ] && [ "$(wc -l < "$trace_count" | tr -d ' ')" = 2 ] || exit 1
  fsr_warp_location fsrtest0 false
  [ ! -f "$FSR_RUN/usque-loc" ]
); then ok "WARP loc + colo cache, expiry, negative caching and reset"; else fail "WARP trace cache"; fi

# 21. Compare release versions without sort -V or jq regex support.
. "$ROOT_DIR/scripts/updater.sh"
if (
  fsr_update_newer v0.10.0 0.9.12 || exit 1
  fsr_update_newer 1.0.0 1.0.0-rc.12 || exit 1
  fsr_update_newer 1.0.0-rc.10 1.0.0-rc.2 || exit 1
  fsr_update_newer 9007199254740993.2.0 9007199254740992.2.0 || exit 1
  for tag in v1.2.3 1.2.3+build.2 1.2.3-alpha 0.99.99; do
    rc=0; fsr_update_newer "$tag" 1.2.3 || rc=$?
    [ "$rc" = 1 ] || exit 1
  done
  for tag in v1.02.3 v1.2.3-01 1.0 2.0.0+ 'v2.0.0/../file'; do
    rc=0; fsr_update_newer "$tag" 1.2.3 || rc=$?
    [ "$rc" = 2 ] || exit 1
  done
); then ok "Updater compares SemVer and rejects invalid tags"; else fail "Updater SemVer"; fi

# A failed lookup started during DoH bootstrap can finish after dns_up
# has already verified a fresh reply and installed a new redirect.
if (
  FSR_RUN="$TMP_TEST/dns-generation"
  FSR_PLATFORM=openwrt
  FSR_ETC="$FSR_RUN/etc"
  mkdir -p "$FSR_ETC" || exit 1
  . "$ROOT_DIR/scripts/dns-lan.sh"
  sed -n '/^dns_withdraw() {$/,/^}/p; /^dns_watch_tick() {$/,/^}/p' \
    "$ROOT_DIR/scripts/smartdns-sync.sh" > "$FSR_RUN/watch.sh"
  . "$FSR_RUN/watch.sh"
  echo "$$" > "$DNS_WATCH"
  SD_ADDR=192.0.2.1
  dns_local_enabled() { return 0; }
  dns_healthy() { echo active > "$DNS_ACTIVE"; return 1; }
  fsr_smartdns_state() { echo owned; }
  dns_serial() { "$@"; }
  dns_down() { rm -f "$DNS_ACTIVE"; }
  fsr_log() { :; }
  dns_watch_tick && [ -s "$DNS_ACTIVE" ] || exit 1
  # A failed check begun against the active redirect must withdraw it at once.
  dns_watch_tick && [ ! -e "$DNS_ACTIVE" ]
); then ok "SmartDNS ignores a pre-activation timeout and still fails open on the first live failure"; else fail "DNS cold-start watch"; fi

# Only the ABI flags and the ELF/program headers are needed for this fixture.
if (
  fixtures="$TMP_TEST/mips-assets"
  mkdir -p "$fixtures" || exit 1
  . "$ROOT_DIR/tests/mips-elf.sh"
  fsr_detect_arch() { echo "$cpu"; }
  curl() {
    output=""
    while [ "$#" -gt 1 ]; do
      if [ "$1" = -o ]; then output="$2"; shift; fi
      shift
    done
    url=$1
    case "$url" in
      https://github.com/Dens777666555/fsr/releases/download/v0.7.7/*)
        cp "$fixtures/${url##*/}" "$output" ;;
      https://api.github.com/repos/Dens777666555/fsr/releases/latest)
        printf '{"tag_name":"v0.7.7","assets":[{"name":"usque-linux-%s-softfloat"},{"name":"SHA256SUMS-usque-softfloat"}]}\n' "$cpu" ;;
      https://api.github.com/repos/Diniboy1123/usque/releases/latest)
        printf '{"tag_name":"v5.0.0","assets":[{"name":"usque_5.0.0_linux_%s.zip"},{"name":"checksums.txt"}]}\n' "$cpu" ;;
      *) return 1 ;;
    esac
  }
  for cpu in mipsle mips; do
    fsr_update_release usque && fsr_update_usque_asset || exit 1
    [ "$UPD_URL" = https://github.com/Dens777666555/fsr/releases/download/v0.7.7 ] || exit 1
    [ "$UPD_TAG" = v5.0.0 ] && [ "$_manifest" = SHA256SUMS-usque-softfloat ] || exit 1
    [ "$_archive" = "usque-linux-$cpu-softfloat" ] || exit 1
    UPD_WORK="$fixtures"
    make_mips_elf "$cpu" 3 > "$fixtures/$_archive"
    fsr_usque_softfloat_elf "$fixtures/$_archive" "$cpu" || exit 1
    other=mips; [ "$cpu" = mipsle ] || other=mipsle
    if fsr_usque_softfloat_elf "$fixtures/$_archive" "$other"; then exit 1; fi
    (cd "$fixtures" && sha256sum "$_archive" > "$_manifest") || exit 1
    fsr_update_verify "$_archive" "$_manifest" || exit 1
    # Run the installer in a sandbox. Only emulate execution of the target
    # machine code, leaving release selection, hashing and ABI checks intact.
    (
      ARCH="$cpu" ALLOW_UNVERIFIED=1 INSTALL_DISK="$fixtures" FSR_PLATFORM=openwrt
      FSR_ETC="$fixtures/$cpu" FSR_RUN="$fixtures/run"
      FSR_USQUE_BIN="$FSR_ETC/usque" FSR_USQUE_DIR="$FSR_ETC/profile"
      mkdir -p "$FSR_USQUE_DIR" "$FSR_RUN" || exit 1
      echo '{}' > "$FSR_USQUE_DIR/config.json"
      echo 'Managed by FSR' > "$FSR_ETC/usque.owned"
      printf '#!/bin/sh\nexit 132\n' > "$FSR_USQUE_BIN"
      chmod 755 "$FSR_USQUE_BIN"
      cp "$FSR_USQUE_BIN" "$fixtures/old"
      sed -n '/^install_usque_softfloat() ($/,/^)/p; /^mark_usque_owned() {$/,/^}/p; /^install_usque() {$/,/^}/p' \
        "$ROOT_DIR/install.sh" > "$fixtures/installer.sh"
      . "$fixtures/installer.sh"
      die() { exit 1; }
      install_free_kb() { echo 4096; }
      fsr_update_usque_version() {
        if cmp -s "$1" "$fixtures/old"; then return 132; fi
        cmp -s "$1" "$fixtures/usque-linux-$cpu-softfloat" || return 1
        echo v5.0.0
      }
      # A changed download cannot be installed even with --allow-unverified.
      cp "$fixtures/$_archive" "$fixtures/good"
      echo bad >> "$fixtures/$_archive"
      if (install_usque) >/dev/null 2>&1; then exit 1; fi
      cmp "$fixtures/old" "$FSR_USQUE_BIN" || exit 1
      cp "$fixtures/good" "$fixtures/$_archive"
      case "$(uname -s)" in
        # MSYS emulates +x by file magic and cannot mark a MIPS ELF executable.
        MSYS*|MINGW*) install_usque_softfloat >/dev/null || exit 1 ;;
        *) install_usque >/dev/null && [ -x "$FSR_USQUE_BIN" ] || exit 1 ;;
      esac
      cmp "$fixtures/good" "$FSR_USQUE_BIN" && grep -qx '{}' "$FSR_USQUE_DIR/config.json"
    ) || exit 1
    make_mips_elf "$cpu" 1 > "$fixtures/$_archive"
    if fsr_usque_softfloat_elf "$fixtures/$_archive" "$cpu" || fsr_update_verify "$_archive" "$_manifest"; then exit 1; fi
    (cd "$fixtures" && sha256sum "$_archive" "$_archive" > "$_manifest") || exit 1
    if fsr_update_verify "$_archive" "$_manifest"; then exit 1; fi
  done
  for cpu in arm64 armv7; do
    fsr_update_release usque && fsr_update_usque_asset || exit 1
    [ "$UPD_REPO:$_archive:$_manifest" = "Diniboy1123/usque:usque_5.0.0_linux_$cpu.zip:checksums.txt" ] || exit 1
  done
); then ok "MIPS LE/BE softfloat ABI and SHA-256 required, ARM retains upstream ZIP"; else fail "usque MIPS assets"; fi

if (
  FSR_USQUE_BIN="$TMP_TEST/usque-sigill"
  printf '#!/bin/sh\n[ "$1" = --version ] && exit 132\necho "usque version: v5.0.0"\n' > "$FSR_USQUE_BIN"
  chmod 755 "$FSR_USQUE_BIN"
  fsr_detect_arch() { echo "$cpu"; }
  cpu=armv7
  if fsr_update_usque_current; then exit 1; fi
  cpu=mipsle
  fsr_update_usque_current && [ "$_repair" = 1 ] && fsr_update_component_needed usque v5.0.0 || exit 1
  printf '#!/bin/sh\n[ "$1" = --version ] && exit 1\necho "usque version: v5.0.0"\n' > "$FSR_USQUE_BIN"
  [ "$(fsr_update_usque_version "$FSR_USQUE_BIN")" = v5.0.0 ] || exit 1
  fsr_update_usque_current && [ "$_repair" = 1 ] && fsr_update_component_needed usque v5.0.0
); then ok "usque SIGILL repair, same-version ABI migration and official version subcommand"; else fail "usque SIGILL"; fi

if (
  FSR_USQUE_DIR="$TMP_TEST/reg-profile"; FSR_RUN="$TMP_TEST/reg-run"
  mkdir "$FSR_RUN" "$FSR_USQUE_DIR" || exit 1
  sed -n '/^usque_registration_tail() ($/,/^)/p' "$ROOT_DIR/www/cgi-bin/api.cgi" > "$TMP_TEST/reg.sh"
  . "$TMP_TEST/reg.sh"
  log="$FSR_RUN/usque-reg.log"
  [ -z "$(usque_registration_tail)" ] || exit 1
  {
    echo 'Illegal instruction'
    for i in 1 2 3 4 5 6 7 8 9; do echo 'opaque personal value'; done
    echo 'Registering with locale zz and model private-device'
    echo 'Failed to register: POST https://sensitive.test/id?key=hidden HTTP 403 Forbidden'
    echo 'dial tcp 192.168.9.28:443 [fd00::aa] i/o timeout token=hidden'
  } > "$log"
  report="$(usque_registration_tail)"
  [ "$(printf '%s\n' "$report" | wc -l)" -eq 13 ] || exit 1
  case "$report" in *'HTTP 403'*'Connection timeout'*) ;; *) exit 1 ;; esac
  case "$report" in *SIGILL*|*opaque*|*sensitive*|*private*|*hidden*|*192.168*|*fd00*) exit 1 ;; esac
  : > "$FSR_USQUE_DIR/config.json"
  [ -z "$(usque_registration_tail)" ]
); then ok "WARP registration diagnostics are bounded, anonymous and absent for configured profiles"; else fail "usque registration log"; fi

# 22. Exercise the real downloader boundary, verifier and lock without network access.
if (
  FSR_RUN="$TMP_TEST/updater"
  fixtures="$TMP_TEST/releases"
  mkdir -p "$fixtures" "$FSR_RUN/updater.lock" || exit 1
  FSR_VERSION=1.0.0
  asset=fsr-v1.1.0.tar.gz
  fsr_update_release() { UPD_TAG=v1.1.0; }
  fsr_update_download() { cp "$fixtures/$1" "$UPD_WORK/$1"; }
  fsr_auto_checkpoint() { echo reached > "$fixtures/checkpoint"; return 1; }
  expect_update_error() {
    rc=0; (fsr_update_run "$1") || rc=$?
    [ "$rc" = "$2" ] || { echo "Expected $1 rc $2, got $rc" >&2; return 1; }
  }
  for component in fsr usque smartdns; do
    expect_update_error "$component" 3 && [ -d "$FSR_RUN/updater.lock" ] || exit 1
  done
  rmdir "$FSR_RUN/updater.lock" || exit 1
  printf '#!/bin/sh\nexit 1\n' > "$fixtures/install.sh"
  (cd "$fixtures" && tar -czf "$asset" install.sh && sha256sum "$asset" > good) || exit 1
  printf '%064d  %s\n' 0 "$asset" > "$fixtures/SHA256SUMS"
  expect_update_error fsr 6 || exit 1
  printf '%064d  other.tar.gz\n' 0 > "$fixtures/SHA256SUMS"
  expect_update_error fsr 6 || exit 1
  cat "$fixtures/good" "$fixtures/good" > "$fixtures/SHA256SUMS"
  expect_update_error fsr 6 || exit 1
  [ ! -e "$fixtures/checkpoint" ] || exit 1
  cp "$fixtures/good" "$fixtures/SHA256SUMS"
  expect_update_error fsr 8 || exit 1
  [ -e "$fixtures/checkpoint" ] && [ -z "$(ls -A "$FSR_RUN")" ]
); then ok "Updater lock, wrong/missing/duplicate SHA-256, failed checkpoint and cleanup"; else fail "Updater guard"; fi

# Exercise the installer's real fetch/verification/extraction path with a
# local checksum fixture. Nothing outside the test tree is executed.
if (
  SRC_DIR="$ROOT_DIR"
  FSR_RUN="$TMP_TEST/d2k-installer"
  mkdir -p "$FSR_RUN/scripts" || exit 1
  sed -n '/^install_d2k() (/,/^)/p' "$ROOT_DIR/install.sh" > "$FSR_RUN/stage"
  . "$FSR_RUN/stage"
  D2K_ARCH=arm64; INSTALL_DISK="$FSR_RUN"
  install_free_kb() { echo 80000; }
  jq() { "$TEST_JQ" "$@"; }
  fsr_d2k_present() { [ -s "$FSR_RUN/called" ]; }
  d2k_path_occupied() { return 1; }
  cat > "$FSR_RUN/scripts/install.sh" <<'D2K'
#!/bin/sh
[ "$D2K_SOURCE" = local ] && [ "$D2K_RELEASE_ID" = d2k-fixture ] || exit 1
echo called > "$D2K_LOCAL/../../called"
D2K
  (cd "$FSR_RUN" && tar -czf file.tar.gz scripts/install.sh) || exit 1
  curl() {
    while [ "$#" -gt 0 ] && [ "$1" != -o ]; do shift; done
    case "$3" in
      https://github.com/necronicle/d2k/releases/latest/download/latest.json)
        printf '{"release_id":"%s","assets":{"arm64":{"sha256":"%s"}}}\n' "$release" "$check" > "$2" ;;
      https://github.com/necronicle/d2k/releases/download/d2k-fixture/d2k-arm64.tar.gz)
        cp "$FSR_RUN/file.tar.gz" "$2" ;;
      *) return 1 ;;
    esac
  }
  release=d2k-fixture
  check="$(printf '%064d' 0)"
  if install_d2k 2>/dev/null || fsr_d2k_present; then exit 1; fi
  check="$(sha256sum "$FSR_RUN/file.tar.gz" | awk '{print $1}')"
  release=../wrong
  if install_d2k 2>/dev/null || fsr_d2k_present; then exit 1; fi
  release=d2k-fixture
  install_d2k && fsr_d2k_present || exit 1
  for path in "$FSR_RUN"/d2k.*; do [ ! -d "$path" ] || exit 1; done
); then ok "D2K pinned release, required SHA-256, local archive and cleanup"; else fail "D2K release installer"; fi

# 23. Portable listing fixtures. CI also runs the CGI against real TARs and ZIPs.
if (
  UPD_WORK="$TMP_TEST/listings"
  mkdir "$UPD_WORK" || exit 1
  tar() {
    printf '%s\n' '-rwxr-xr-x 0/0 10 2026-01-01 00:00 install.sh'
    printf '%s 0/0 10 2026-01-01 00:00 %s\n' "$kind" "$member"
  }
  unzip() {
    printf '  10  01-01-2026 00:00 usque\n  10  01-01-2026 00:00 %s\n  20  2 files\n' "$member"
  }
  member=README.md; kind=-rw-r--r--
  fsr_update_tar_safe test && fsr_update_zip_safe test || exit 1
  for member in ../file /tmp/file a/../../file '..\file' 'C:\temp\file'; do
    if fsr_update_tar_safe test || fsr_update_zip_safe test; then exit 1; fi
  done
  member=link; kind=lrwxrwxrwx
  if fsr_update_tar_safe test; then exit 1; fi
  member=usque
  if fsr_update_zip_safe test; then exit 1; fi
  exit 0
); then ok "Updater rejects traversal, absolute paths, TAR links and duplicate ZIP executables"; else fail "Archive checks"; fi

# 24. Recovery covers old files, hidden entries and removal of newly added code.
if (
  root="$TMP_TEST/panel"
  FSR_PLATFORM=openwrt
  FSR_SHARE="$root/share"
  FSR_BIN="$root/bin"
  FSR_RUN="$root/run"
  FSR_INIT="$root/init"
  UPD_PREV="$FSR_RUN/prev-fsr"
  mkdir -p "$FSR_SHARE/scripts" "$FSR_BIN" "$FSR_RUN" || exit 1
  web="$FSR_SHARE/www"
  mkdir -p "$web/cgi-bin" || exit 1
  for asset in index.html assets.js i18n.js manifest.json favicon.svg cgi-bin/api.cgi; do
    printf '#!/bin/sh\nexit 0\n' > "$web/$asset"
    chmod 600 "$web/$asset" || exit 1
  done
  echo old > "$FSR_SHARE/scripts/test"
  echo hidden > "$FSR_SHARE/.installed"
  printf '#!/bin/sh\necho cli\n' > "$FSR_BIN/fsr"
  printf '#!/bin/sh\necho "$1" > "$FSR_RUN/restarted"\n' > "$FSR_INIT"
  chmod 755 "$FSR_INIT" "$FSR_BIN/fsr"
  fsr_update_save_panel || exit 1
  echo changed > "$FSR_SHARE/scripts/test"
  echo added > "$FSR_SHARE/extra"
  rm "$FSR_SHARE/.installed" "$FSR_INIT" "$FSR_BIN/fsr"
  (umask 077; fsr_update_restore_panel) || exit 1
  [ -x "$web/cgi-bin/api.cgi" ] || exit 1
  if [ "$(uname -s)" = Linux ]; then
    for asset in index.html assets.js i18n.js manifest.json favicon.svg; do
      [ "$(stat -c %a "$web/$asset")" = 644 ] || exit 1
    done
    [ "$(stat -c %a "$web")" = 755 ] && [ "$(stat -c %a "$web/cgi-bin")" = 755 ] || exit 1
  fi
  [ "$(cat "$FSR_RUN/restarted")" = restart ] && [ -x "$FSR_BIN/fsr" ] &&
    [ "$("$FSR_BIN/fsr")" = cli ] && [ "$(cat "$FSR_SHARE/scripts/test")" = old ] &&
    [ "$(cat "$FSR_SHARE/.installed")" = hidden ] && [ ! -e "$FSR_SHARE/extra" ]
); then ok "Panel snapshot restores the exact tree, CLI and init before restart"; else fail "Panel recovery"; fi

# No restored LuCI helper is required. Ignore unowned files, stale hashes
# and extra entries even when a failed version put them into its receipt.
if (
  mkdir "$TMP_TEST/luci-recovery" || exit 1
  fixture="$(readlink -f "$TMP_TEST/luci-recovery")" || exit 1
  sed -n '/^fsr_update_clean_luci() ($/,/^)/p' "$ROOT_DIR/scripts/updater.sh" |
    sed "s|/usr/share/luci/menu.d/luci-app-fsr.json|$fixture/menu|g;s|/www/luci-static/resources/view/fsr.js|$fixture/view|g;s|/tmp/luci-indexcache|$fixture/luci-indexcache|g" > "$fixture/cleanup"
  . "$fixture/cleanup"
  echo ours > "$fixture/menu"
  echo ours > "$fixture/view"
  echo foreign > "$fixture/extra"
  touch "$fixture/luci-indexcache.tmp"
  sha256sum "$fixture/menu" "$fixture/view" "$fixture/extra" > "$fixture/luci.sha256"
  echo edited > "$fixture/view"
  FSR_PLATFORM=keenetic_entware
  fsr_update_clean_luci "$fixture" && [ -f "$fixture/menu" ] && [ -f "$fixture/luci-indexcache.tmp" ] || exit 1
  FSR_PLATFORM=openwrt
  fsr_update_clean_luci "$fixture" &&
    [ ! -e "$fixture/menu" ] && [ ! -e "$fixture/luci-indexcache.tmp" ] &&
    grep -qx edited "$fixture/view" && grep -qx foreign "$fixture/extra"
); then ok "Emergency LuCI cleanup is limited to unchanged, known OpenWrt assets"; else fail "LuCI cleanup ownership"; fi

# 25. Simulate elapsed time in the worker without sleeping or contacting a router.
if (
  FSR_PORT=18095
  FSR_RUN="$TMP_TEST/health"
  mkdir "$FSR_RUN" || exit 1
  jq() { "$TEST_JQ" "$@"; }
  tick=0
  date() { echo "$tick"; }
  sleep() { tick=$((tick + $1)); echo "$tick" > "$FSR_RUN/elapsed"; }
  curl() {
    case "$*" in
      *"--noproxy *"*"http://127.0.0.1:18095/cgi-bin/api.cgi?action=status&lite=1") ;;
      *) return 1 ;;
    esac
    while [ "$#" -gt 1 ] && [ "$1" != -o ]; do shift; done
    [ "$1" = -o ] && [ -f "$2" ] || return 1
    printf '%s' "$body" > "$2"
    if [ "$tick" -ge "$ready" ]; then echo 200; else echo 302; fi
  }
  body='{"ok":true,"version":"9.0.0"}'
  ready=2
  fsr_update_panel_ready 9.0.0 && [ "$(cat "$FSR_RUN/elapsed")" = 2 ] || exit 1
  ready=10
  if fsr_update_panel_ready 9.0.0; then exit 1; fi
  [ "$(cat "$FSR_RUN/elapsed")" = 10 ] || exit 1
  ready=0
  if fsr_update_panel_ready 9.0.1; then exit 1; fi
  body='{"ok":true}'
  if fsr_update_panel_ready 9.0.0; then exit 1; fi
  fsr_update_panel_ready || exit 1
  for body in '' '<html>' '{"ok":false}' '{"ok":"true"}' '{} {"ok":true}'; do
    if fsr_update_panel_ready; then exit 1; fi
  done
  [ -z "$(find "$FSR_RUN" -name 'health.*')" ]
); then ok "Loopback requires HTTP 200, one successful JSON status and the expected release"; else fail "Panel health"; fi

# 26. Only the owner releases the lock. A pending network change blocks upgrades too.
if (
  FSR_RUN="$TMP_TEST/shared-lock"
  mkdir "$FSR_RUN" && fsr_update_lock || exit 1
  fsr_in_operation || exit 1
  previous_receipt="$FSR_LOCK_RECEIPT"
  for component in fsr usque smartdns opera; do
    rc=0; (fsr_update_run "$component") || rc=$?
    [ "$rc" = 3 ] && [ -d "$FSR_RUN/update.lock" ] || exit 1
  done
  fsr_update_unlock
  mkdir "$FSR_RUN/update.lock" || exit 1
  FSR_LOCK_RECEIPT="$previous_receipt"
  if fsr_in_operation; then exit 1; fi
  fsr_update_unlock
  rmdir "$FSR_RUN/update.lock" || exit 1
  : > "$FSR_RUN/arm.state"
  rc=0; (fsr_update_run fsr) || rc=$?
  [ "$rc" = 3 ] && [ ! -e "$FSR_RUN/update.lock" ]
); then ok "Shared component lock and network checkpoint exclusion"; else fail "Shared lock"; fi

# 27. Having a tunnel service alone does not make the executable ours.
if (
  FSR_PLATFORM=keenetic_entware
  FSR_ETC="$TMP_TEST/owned"
  mkdir "$FSR_ETC"
  FSR_USQUE_BIN="$FSR_ETC/usque"
  printf '#!/bin/sh\necho foreign\n' > "$FSR_USQUE_BIN"
  chmod 755 "$FSR_USQUE_BIN"
  fsr_usque_managed() { return 0; }
  fsr_update_usque_version() { echo unexpected > "$FSR_ETC/called"; return 1; }
  rc=0; fsr_update_usque || rc=$?
  [ "$rc" = 5 ] && [ ! -e "$FSR_ETC/called" ] || exit 1
  echo unrelated > "$FSR_ETC/usque.owned"
  if fsr_update_usque_owned; then exit 1; fi
  echo 'Managed by FSR' > "$FSR_ETC/usque.owned"
  fsr_update_usque_owned
); then ok "Keenetic refuses unowned usque before execution"; else fail "usque ownership"; fi

# 28. opkg may return success without changing the installed package.
if (
  FSR_RUN="$TMP_TEST/dns-upgrade"
  FSR_SCRIPTS="$FSR_RUN"
  mkdir "$FSR_RUN"
  printf '#!/bin/sh\necho "$1" > "$FSR_RUN/apply"\n' > "$FSR_SCRIPTS/smartdns-sync.sh"
  chmod 755 "$FSR_SCRIPTS/smartdns-sync.sh"
  fsr_update_dns_safe() { return 0; }
  fsr_update_checkpoint() { return 0; }
  fsr_update_dns_socket() { [ -f "$FSR_RUN/socket" ]; }
  sleep() { :; }
  opkg() {
    case "$*" in
      "status smartdns") printf 'Version: %s\nStatus: install user installed\n' "$(cat "$FSR_RUN/version")" ;;
      update) return 0 ;;
      "upgrade smartdns") echo "$next" > "$FSR_RUN/version" ;;
      *) return 1 ;;
    esac
  }
  SMARTDNS_MODE=local
  MOD_SMARTDNS=1
  echo 1 > "$FSR_RUN/version"
  next=1
  rc=0; fsr_update_smartdns || rc=$?
  [ "$rc" = 16 ] && [ ! -e "$FSR_RUN/apply" ] || exit 1
  next=2
  rc=0; fsr_update_smartdns || rc=$?
  [ "$rc" = 17 ] && [ "$(cat "$FSR_RUN/apply")" = apply ] || exit 1
  next=3
  : > "$FSR_RUN/socket"
  fsr_update_smartdns
); then ok "SmartDNS requires a changed version and a working local socket"; else fail "SmartDNS result"; fi

# 29. Run only the counter from the real self-check, with no network probes.
if (
  sed -n '/^  _tg_rules=/p' "$ROOT_DIR/scripts/selfcheck.sh" > "$TMP_TEST/rules.sh"
  ip() { printf '%s\n' "$rules"; }
  rules='15100: ignored'
  . "$TMP_TEST/rules.sh"
  [ "$_tg_rules" = 0 ] || exit 1
  rules="$(printf '1510: first\n1511: ignored\n1510: second\n')"
  . "$TMP_TEST/rules.sh"
  [ "$_tg_rules" = 2 ]
); then ok "Telegram selfcheck counts only rule 1510 and prints a single zero"; else fail "Rule 1510"; fi

# Group KPIs must not mistake a Telegram-only route or foreign policy for YouTube.
if (
  TABLE=199
  FSR_RUN="$TMP_TEST/coverage"
  FSR_PRESETS="$FSR_RUN/presets"
  mkdir -p "$FSR_PRESETS"
  sed -n '/^route_summary() {$/,/^}$/p' "$ROOT_DIR/www/cgi-bin/api.cgi" > "$FSR_RUN/summary.sh"
  . "$FSR_RUN/summary.sh"
  printf '# header\n198.51.100.2/32  # video\n198.51.100.3\n' > "$FSR_PRESETS/youtube.list"
  printf '198.51.101.0/24\n' > "$FSR_PRESETS/telegram.list"
  printf '198.51.102.0/24\n' > "$FSR_PRESETS/iptv.list"
  printf '198.51.103.0/24\n' > "$FSR_PRESETS/custom.list"
  printf '192.0.2.4\n' > "$FSR_PRESETS/exclude_clients.list"
  cat > "$FSR_RUN/routes.applied" <<'LEDGER'
default usque0 19900 199
1500 192.0.2.0/24 198.51.100.2/32 199
1500 192.0.2.0/24 198.51.100.3 199
1510 192.0.2.0/24 198.51.101.0/24 199
1500 192.0.2.0/24 198.51.102.0/24 199
LEDGER
  ip() {
    cat <<'RULES'
1500: from 192.0.2.0/24 to 198.51.100.2 lookup 199
1500: from 192.0.2.0/24 to 198.51.100.3 lookup 1990
1510: from 192.0.2.0/24 to 198.51.101.0/24 table 199
1500: from 192.0.3.0/24 to 198.51.102.0/24 lookup 199
1500: from 192.0.2.0/24 to 198.51.103.0/24 lookup 199
RULES
  }
  [ "$(route_summary)" = "4 2 1 1 1 1 1 1 0 0" ] || exit 1
  : > "$FSR_RUN/routes.applied"
  [ "$(route_summary)" = "4 2 1 1 1 1 0 0 0 0" ] || exit 1
  ip() { :; }
  [ "$(route_summary)" = "0 2 1 1 1 1 0 0 0 0" ]
); then ok "Dashboard counts only live owned rules for each group"; else fail "Group rule status"; fi

# 30. Interrupt the final rename. A partial copy must not replace a live file.
if (
  FSR_RUN="$TMP_TEST/restore"
  mkdir "$FSR_RUN"
  src="$TMP_TEST/saved-conf"
  dst="$TMP_TEST/current-conf"
  echo new > "$src"
  echo old > "$dst"
  if (
    mv() { if [ "$3" = "$dst" ]; then return 1; fi; command mv "$@"; }
    fsr_restore_file "$src" "$dst" 600
  ); then exit 1; fi
  [ "$(cat "$dst")" = old ] && [ -z "$(ls -A "$FSR_RUN")" ] || exit 1
  fsr_restore_file "$src" "$dst" 600 && [ "$(cat "$dst")" = new ]
); then ok "Rollback preserves live files when the final rename fails"; else fail "Atomic rollback"; fi

# 31. Exercise the actual dispatch policy without starting any service.
if (
  FSR_RUN="$TMP_TEST/cgi-lock"
  mkdir "$FSR_RUN" && fsr_update_lock || exit 1
  sed -n '/^authorize_action() {$/,/^}$/p' "$ROOT_DIR/www/cgi-bin/api.cgi" > "$TMP_TEST/policy"
  . "$TMP_TEST/policy"
  require_post_csrf() { :; }
  api_error() { echo "$1 $2"; exit 0; }
  REQUEST_METHOD=POST
  for ACTION in d2k_start service_restart rollback toggle presets fsr_update_install; do
    [ "$(authorize_action)" = "409 Conflict updater_busy" ] || exit 1
  done
  for ACTION in selfcheck probe_site diag_export check_all_updates confirm_net detect_dns test_ai_providers; do
    [ -z "$(authorize_action)" ] || exit 1
  done
  REQUEST_METHOD=GET
  ACTION=presets
  [ -z "$(authorize_action)" ] && [ -d "$FSR_RUN/update.lock" ]
); then ok "CGI blocks writes while allowing checks and confirmation"; else fail "CGI update policy"; fi

# 32. An expired timer cannot consume the token during a component update.
if (
  FSR_RUN="$TMP_TEST/delayed"
  mkdir "$FSR_RUN" && fsr_update_lock || exit 1
  cp "$ROOT_DIR/scripts/rollback-arm.sh" "$FSR_RUN/" || exit 1
  printf '#!/bin/sh\ntouch "$FSR_RUN/fired"\n' > "$FSR_RUN/rollback.sh"
  chmod 755 "$FSR_RUN/rollback.sh"
  arm() { FSR_LIB="$ROOT_DIR/scripts/lib.sh" sh "$FSR_RUN/rollback-arm.sh" "$@"; }
  pending="$(arm arm cp-delay 0)" || exit 1
  sleep 1
  [ -s "$FSR_RUN/arm.state" ] && [ -d "$FSR_RUN/update.lock" ] || exit 1
  arm confirm "$pending" || exit 1
  fsr_update_unlock
  # Give the waiting timer one full retry interval to notice confirmation.
  sleep 2
  [ ! -e "$FSR_RUN/arm.state" ] && [ ! -e "$FSR_RUN/fired" ]
); then ok "Rollback timer preserves the pending token during an update"; else fail "Timer during update"; fi

# Even a valid CSRF/arm token cannot confirm a dead AWG path or replace
# that timer with a different mutation. Exercise the real timeout body.
if (
  FSR_RUN="$TMP_TEST/awg-timer"
  mkdir "$FSR_RUN" || exit 1
  cp "$ROOT_DIR/scripts/rollback-arm.sh" "$FSR_RUN/" || exit 1
  printf '#!/bin/sh\necho "$*" > "$FSR_RUN/fired"\n' > "$FSR_RUN/rollback.sh"
  chmod 755 "$FSR_RUN/rollback.sh"
  arm() { FSR_LIB="$ROOT_DIR/scripts/lib.sh" sh "$FSR_RUN/rollback-arm.sh" "$@"; }
  pending="$(arm arm cp-masque 2 awg)" || exit 1
  if arm confirm "$pending" || arm arm another 10; then exit 1; fi
  [ -f "$FSR_RUN/arm.state" ] || exit 1
  sleep 3
  [ ! -f "$FSR_RUN/arm.state" ] && grep -qx 'cp-masque awg' "$FSR_RUN/fired"
); then ok "AWG trial rejects early confirmation and rolls back to MASQUE"; else fail "AWG timer"; fi

# 33. Never publish an incomplete or empty checkpoint, even with globbing off.
if (
  FSR_BACKUP="$TMP_TEST/manual"
  FSR_PRESETS="$TMP_TEST/manual-lists"
  mkdir "$FSR_PRESETS" || exit 1
  printf '192.0.2.1\n' > "$FSR_PRESETS/custom.list"
  set -f
  path="$(fsr_backup_create good)" && [ -f "$path/presets/custom.list" ] || exit 1
  fsr_snapshot_valid "$path" || exit 1
  rm "$path/presets/custom.list" || exit 1
  if fsr_snapshot_valid "$path"; then exit 1; fi
  cp() {
    case "$*" in *custom.list*) return 1 ;; esac
    command cp "$@"
  }
  if fsr_backup_create broken >/dev/null 2>&1; then exit 1; fi
  [ ! -e "$FSR_BACKUP/broken" ] && [ "$(cat "$FSR_BACKUP/latest.path")" = "$path" ] || exit 1
  FSR_BACKUP="$FSR_CONF/blocked"
  if fsr_backup_create no_space >/dev/null 2>&1; then exit 1; fi
  mkdir "$TMP_TEST/legacy" || exit 1
  printf 'FSR_PORT="invalid"\n' > "$TMP_TEST/legacy/fsr.conf"
  if fsr_snapshot_valid "$TMP_TEST/legacy"; then exit 1; fi
  printf 'FSR_PORT="8095"\n' > "$TMP_TEST/legacy/fsr.conf"
  touch "$TMP_TEST/legacy/presets"
  if fsr_snapshot_valid "$TMP_TEST/legacy"; then exit 1; fi
  exit 0
); then ok "Manual backup rejects failed copies and inaccessible storage, checks inventory"; else fail "Manual backup"; fi

# 34. Exercise the actual CLI, watchdog and NDM entry points against a held lock.
if (
  testroot="$TMP_TEST/entry"
  export FSR_RUN="$testroot/run" FSR_SHARE="$testroot/share/fsr"
  export FSR_SCRIPTS="$FSR_SHARE/scripts" FSR_LIB="$FSR_SHARE/scripts/lib.sh"
  mkdir -p "$testroot/bin" "$FSR_SCRIPTS" "$FSR_RUN/update.lock" || exit 1
  cp "$ROOT_DIR/scripts/lib.sh" "$ROOT_DIR/scripts/platform.sh" "$ROOT_DIR/scripts/usque-watchdog.sh" "$FSR_SCRIPTS/" || exit 1
  cp "$ROOT_DIR/bin/fsr" "$testroot/bin/fsr"
  sed "s|/opt/share/fsr|$FSR_SHARE|g" "$ROOT_DIR/etc/ndm/114-fsr-fw.sh" > "$testroot/hook"
  printf '#!/bin/sh\necho called >> "$FSR_RUN/unexpected"\n' > "$FSR_SCRIPTS/routes-sync.sh"
  chmod 755 "$FSR_SCRIPTS/routes-sync.sh"
  cat >> "$FSR_LIB" <<'ENTRY'
FSR_INIT="$FSR_SCRIPTS/routes-sync.sh"
fsr_usque_managed() { return 0; }
fsr_backup_create() { echo called >> "$FSR_RUN/unexpected"; }
ENTRY
  for op in start stop restart backup rollback sync; do
    if sh "$testroot/bin/fsr" "$op" > /dev/null 2>&1; then exit 1; fi
  done
  sh "$FSR_SCRIPTS/usque-watchdog.sh" || exit 1
  table=nat sh "$testroot/hook" || exit 1
  [ -d "$FSR_RUN/update.lock" ] && [ ! -e "$FSR_RUN/unexpected" ] &&
    [ ! -e "$FSR_RUN/usque-fails" ] || exit 1
  rmdir "$FSR_RUN/update.lock" || exit 1
  if sh "$testroot/bin/fsr" backup >/dev/null 2>&1; then exit 1; fi
  [ -s "$FSR_RUN/unexpected" ] && [ ! -d "$FSR_RUN/update.lock" ] || exit 1
  rm -f "$FSR_RUN/unexpected"
  sh "$testroot/bin/fsr" sync && [ -s "$FSR_RUN/unexpected" ] && [ ! -d "$FSR_RUN/update.lock" ]
); then ok "CLI, watchdog and firewall hook respect an existing lock"; else fail "Entry-point lock"; fi

# 35. Read NUL-separated fixture arguments and intercept every signal locally.
if (
  FSR_RUN="$TMP_TEST/pid-check"
  proc="$FSR_RUN/proc"
  mkdir -p "$proc/43210" || exit 1
  FSR_LIB="$ROOT_DIR/scripts/lib.sh"
  sed "s|/proc/|$proc/|g" "$FSR_LIB" > "$FSR_RUN/lib.sh"
  . "$FSR_RUN/lib.sh"
  FSR_HTTPD=lighttpd
  args="$proc/43210/cmdline"
  kill() { echo "$*" >> "$FSR_RUN/signals"; rm -f "$args"; }
  printf '%s\0' /opt/sbin/lighttpd -f /opt/etc/lighttpd/lighttpd.conf > "$args"
  for role in panel watchdog usque smartdns; do
    echo 43210 > "$FSR_RUN/test.pid"
    fsr_stop_pid "$FSR_RUN/test.pid" "$role" || exit 1
  done
  [ ! -e "$FSR_RUN/signals" ] || exit 1
  printf '%s\0' /bin/sh "$FSR_SCRIPTS/usque-watchdog.sh" loop > "$args"
  fsr_owns_pid 43210 watchdog || exit 1
  printf '%s\0' "$FSR_USQUE_BIN" -c "$FSR_USQUE_DIR/config.json" nativetun --on-connect "$FSR_USQUE_DIR/on-connect.sh" > "$args"
  fsr_owns_pid 43210 usque || exit 1
  echo 43210 > "$FSR_RUN/test.pid"
  printf '%s\0' /opt/sbin/lighttpd -f "$FSR_ETC/lighttpd.conf" > "$args"
  fsr_stop_pid "$FSR_RUN/test.pid" panel && [ "$(cat "$FSR_RUN/signals")" = "-TERM 43210" ]
); then ok "PID ownership requires the service and FSR arguments before signaling"; else fail "PID ownership"; fi

# Exercise the actual status serializer with unsmoothed KiB values and
# synthetic procfs. No daemon is started and kill is limited to a mock -0.
if (
  FSR_RUN="$TMP_TEST/ram"
  proc="$FSR_RUN/proc"
  mkdir -p "$proc"
  sed "s|/proc/|$proc/|g" "$ROOT_DIR/scripts/lib.sh" > "$FSR_RUN/lib.sh"
  . "$FSR_RUN/lib.sh"
  sed -n '/^proc_info_json() {/,/^list_entries_json() {/p' "$ROOT_DIR/www/cgi-bin/api.cgi" |
    sed "\$d; s|/proc/|$proc/|g" > "$FSR_RUN/processes.sh"
  . "$FSR_RUN/processes.sh"
  FSR_PLATFORM=openwrt FSR_HTTPD=uhttpd FSR_DNS_STATE=owned FSR_PID="$FSR_RUN/uhttpd.pid"
  USQUE_IFACE=usque0 D2K_PRESENT=true
  fsr_usque_managed() { return 0; }
  kill() { [ "$1" = -0 ] && [ -s "$proc/$2/status" ]; }
  pidof() {
    case "$1" in d2kd) echo 52002 ;; d2kc) echo 52003 ;; d2ktg) echo 52004 ;; *) echo 52008 ;; esac
  }
  fsr_opera_owned() { _op_pid=52007; [ -f "$FSR_RUN/opera-proxy.owner" ]; }
  fsr_hev_owned() { _hev_pid=52008; [ -f "$FSR_RUN/opera-tun.owner" ]; }
  for n in 1 2 3 4 5 6 7 8; do
    mkdir "$proc/5200$n"
    printf 'VmSize:\t99999 kB\nVmRSS:\t%s kB\n' "$((n*1024+31))" > "$proc/5200$n/status"
  done
  echo 52001 > "$FSR_RUN/usque.pid"
  printf '%s\0' "$FSR_SBIN/warp-cli" -awg -config "$FSR_USQUE_DIR/awg.json" -tun usque0 \
    -status-file "$FSR_RUN/usque-loc" -route-hook "$FSR_SCRIPTS/warp-country.sh" > "$proc/52001/cmdline"
  echo 52005 > "$FSR_PID"
  printf '%s\0' /usr/sbin/uhttpd -h "$FSR_WWW" > "$proc/52005/cmdline"
  echo 52006 > "$FSR_RUN/smartdns.pid"
  printf '%s\0' smartdns -c "$FSR_ETC/smartdns.conf" -p "$FSR_RUN/smartdns.pid" > "$proc/52006/cmdline"
  echo 52007 > "$FSR_RUN/opera-proxy.pid"
  echo 52008 > "$FSR_RUN/opera-tun.pid"
  touch "$FSR_RUN/opera-proxy.owner" "$FSR_RUN/opera-tun.owner"
  processes_json | "$TEST_JQ" -e '
    map(.name)==["usque","d2kd","d2kc","d2ktg","uhttpd","smartdns","opera-proxy","hev-socks5-tunnel"] and
    all(.[]; .running and (.rss_kb==((.pid-52000)*1024+31)) and .rss_mb==(.pid-52000)) and
    (.[1].rss_kb+.[2].rss_kb==5182) and .[3].rss_kb==4127 and
    (.[6].rss_kb+.[7].rss_kb==15422)' >/dev/null || exit 1
  D2K_PRESENT=false FSR_DNS_STATE=foreign
  rm "$FSR_RUN/opera-tun.owner" "$FSR_RUN/opera-proxy.owner"
  echo foreign > "$proc/52001/cmdline"
  echo 'VmRSS: bad' > "$proc/52005/status"
  processes_json | "$TEST_JQ" -e 'length==5 and all(.[]; .running==false and .pid==0 and .rss_kb==0 and .rss_mb==0)' >/dev/null
); then ok "Per-service VmRSS: AWG, D2K, Telegram, panel, DNS, Opera and stale owners"; else fail "Service process memory"; fi

# 36. Never overwrite a live configuration after a failed transform.
if (
  FSR_CONF="$TMP_TEST/save.conf"
  echo 'MOD_TELEGRAM="1"' > "$FSR_CONF"
  awk() { return 1; }
  if fsr_set_conf MOD_TELEGRAM 0; then exit 1; fi
  grep -qx 'MOD_TELEGRAM="1"' "$FSR_CONF"
); then ok "Failed setting write preserves the previous configuration"; else fail "Settings failure"; fi

# 37. New settings are validated as complete values before any launch.
if (
  FSR_CONF="$TMP_TEST/warp.conf"
  cat > "$FSR_CONF" <<'CONF'
USQUE_ENDPOINT="162.159.193.1"
USQUE_PORT="8443"
USQUE_SNI="consumer-masque.cloudflareclient.com"
OPERA_AUTO_FALLBACK=1
WARP_DONOR_SOCKS="127.0.0.1:1080"
CONF
  fsr_load_conf
  [ "$USQUE_ENDPOINT:$USQUE_PORT" = 162.159.193.1:8443 ] &&
    [ "$USQUE_SNI" = consumer-masque.cloudflareclient.com ] &&
    [ "$WARP_DONOR_SOCKS" = 127.0.0.1:1080 ] && [ "$OPERA_AUTO_FALLBACK" = 1 ] || exit 1
  cat > "$FSR_CONF" <<'CONF'
USQUE_ENDPOINT="127.0.0.1"
USQUE_PORT="65536"
USQUE_SNI="invalid -s bad"
OPERA_AUTO_FALLBACK=2
WARP_DONOR_SOCKS="name@127.0.0.1:1080"
CONF
  fsr_load_conf
  [ -z "$USQUE_ENDPOINT$USQUE_PORT$USQUE_SNI$WARP_DONOR_SOCKS" ] && [ "$OPERA_AUTO_FALLBACK" = 0 ] || exit 1
  fsr_valid_donor 192.0.2.44:65535 || exit 1
  for invalid in ':80' '::1:80' '192.0.2.1:00' '224.0.0.1:1080' '1.2.3.04:999' '1.2.3.256:8888'; do
    if fsr_valid_donor "$invalid"; then exit 1; fi
  done
); then ok "WARP configuration, UDP SOCKS5 and fallback validation"; else fail "WARP config"; fi

# 38. A link, an old counter or a surviving trace alone cannot mean success.
if (
  FSR_RUN="$TMP_TEST/warp-health"
  mkdir "$FSR_RUN" || exit 1
  MOD_YOUTUBE_IPTV=1
  fsr_warp_running() { [ "$1" = true ]; }
  check_health() {
    expected="$1"; shift
    [ "$(fsr_warp_health "$@" 1000)" = "$expected" ] || exit 1
  }
  check_health ok true true 1 1 ""
  check_health ok true true 1 0 FRA
  check_health degraded true true 0 1 NL
  check_health degraded true true 1 0 ""
  check_health down false true 1 1 NL
  check_health down true false 1 1 NL
  echo '1 850' > "$FSR_RUN/usque-fails"
  check_health degraded true true 1 1 NL
  echo '1 849' > "$FSR_RUN/usque-fails"
  check_health ok true true 1 1 NL
  touch "$FSR_RUN/usque-failopen"
  check_health degraded true true 1 1 NL
  check_health degraded false false 0 0 ""
  MOD_YOUTUBE_IPTV=0
  check_health down false false 0 0 ""
); then ok "WARP ok/degraded/down and Fail-Open override"; else fail "WARP status"; fi

# 39. A UDP send is insufficient. A genuine QUIC reply echoes both IDs.
if (
  . "$ROOT_DIR/scripts/warp-probe.sh"
  packet="$TMP_TEST/reply"
  printf '\200\000\000\000\000\010%s\010%s\000\000\000\001' 12345678 abcdef01 > "$packet"
  fsr_probe_vn_reply "$packet" abcdef01 12345678 || exit 1
  if fsr_probe_vn_reply "$packet" abcdef00 12345678; then exit 1; fi
  printf '\200\000\000\000\000\010%s\010%s\000\000\000\002' 12345678 abcdef01 > "$packet"
  if fsr_probe_vn_reply "$packet" abcdef01 12345678; then exit 1; fi
  for ip in 162.159.197.1 162.159.199.1 162.159.199.2; do
    for port in 443 8443 4443 500 1701 4500; do fsr_warp_pair "$ip" "$port" || exit 1; done
  done
  if fsr_warp_pair 162.159.199.1 80 || fsr_warp_pair 162.159.199.3 443 ||
     fsr_warp_pair 192.0.2.1 443; then exit 1; fi
); then ok "Fixed WARP candidates and validated QUIC negotiation"; else fail "QUIC reply"; fi

# 40. ELF size, magic, class, endianness and machine must match the router.
if (
  elf="$TMP_TEST/elf"
  for arch in arm64 armv7 mipsle mips; do
    case "$arch" in
      arm64) format='\002\001'; machine='\002\000\267\000\001\000\000\000' ;;
      armv7) format='\001\001'; machine='\002\000\050\000\001\000\000\000' ;;
      mipsle) format='\001\001'; machine='\002\000\010\000\001\000\000\000' ;;
      mips) format='\001\002'; machine='\000\002\000\010\000\000\000\001' ;;
    esac
    # Use the format string here so POSIX sh and BusyBox agree on octal bytes.
    printf "\177ELF$format\001\000\000\000\000\000\000\000\000\000$machine" > "$elf"
    fsr_opera_elf "$elf" "$arch" || exit 1
    for other in arm64 armv7 mipsle mips unknown; do
      if [ "$arch" != "$other" ] && fsr_opera_elf "$elf" "$other"; then exit 1; fi
    done
  done
  printf '\177ELF' > "$elf"
  if fsr_opera_elf "$elf" arm64; then exit 1; fi
); then ok "Opera Proxy ELF checks for four architectures"; else fail "Opera ELF"; fi

# Optional opkg helper, including the Entware autostart guard.
if (
  FSR_PLATFORM=keenetic_entware
  FSR_BIN="$TMP_TEST/hev-bin"; FSR_SBIN="$FSR_BIN"; FSR_INIT="$FSR_BIN/S96fsr"
  mkdir "$FSR_BIN" || exit 1
  boot="$FSR_BIN/S99hev-socks5-tunnel"
  opkg() {
    case "$*" in
      'list-installed hev-socks5-tunnel') return 0 ;;
      'install hev-socks5-tunnel')
        echo install >> "$FSR_BIN/events"
        printf '#!/bin/sh\nexit 1\n' > "$FSR_BIN/hev-socks5-tunnel"
        chmod 755 "$FSR_BIN/hev-socks5-tunnel"
        printf '%s\n' 'ENABLED=yes' 'PROCS=hev-socks5-tunnel' 'ARGS="/opt/etc/$PROCS/main.yml"' > "$boot" ;;
      *) return 1 ;;
    esac
  }
  echo external > "$boot"
  if fsr_install_hev; then exit 1; fi
  grep -qx external "$boot" && [ ! -e "$FSR_BIN/events" ] || exit 1
  rm "$boot"
  fsr_install_hev && fsr_hev_binary && grep -qx 'ENABLED=no' "$boot" || exit 1
  echo 'ENABLED=yes' > "$boot"
  fsr_install_hev && grep -qx 'ENABLED=yes' "$boot" && [ "$(wc -l < "$FSR_BIN/events")" -eq 1 ]
); then ok "Optional HEV install preserves existing Entware service"; else fail "HEV package isolation"; fi

# The selection file is a hint. A matching live route and ledger are required.
if (
  FSR_RUN="$TMP_TEST/route-state"; mkdir "$FSR_RUN" || exit 1
  ROUTE_TABLE=199; USQUE_IFACE=usque0
  [ "$(fsr_route_iface)" = usque0 ] || exit 1
  echo 'eth0' > "$FSR_RUN/active-tunnel"
  [ "$(fsr_route_iface)" = usque0 ] || exit 1
  fsr_warp_state active-tunnel opera0 || exit 1
  [ "$(fsr_route_iface)" = opera0 ] || exit 1
  ip() {
    case "$*" in
      'link show opera0') echo '1: opera0: <POINTOPOINT,UP> state UNKNOWN' ;;
      'route show table 199') echo "default dev opera0 scope link metric $metric" ;;
      *) return 1 ;;
    esac
  }
  metric=19900
  if fsr_route_active opera0; then exit 1; fi
  echo 'default opera0 19900 199' > "$FSR_RUN/routes.applied"
  fsr_route_active opera0 || exit 1
  if fsr_route_active usque0; then exit 1; fi
  metric=202
  if fsr_route_active opera0; then exit 1; fi
  rm "$FSR_RUN/active-tunnel"
  [ "$(fsr_route_iface)" = opera0 ]
); then ok "Active tunnel needs matching link, ledger and exact default metric"; else fail "Active tunnel"; fi

# BusyBox builds without GNU od -An must use the real hexdump applet for both formats.
if [ -z "$TEST_BUSYBOX$TEST_HEXDUMP" ]; then
  if [ "${GITHUB_ACTIONS:-}" = true ]; then
    fail "CI requires BusyBox or hexdump"
  else
    printf '[SKIP] BusyBox hexdump regression requires busybox or hexdump\n'
  fi
elif (
  . "$ROOT_DIR/scripts/warp-probe.sh"
  od() {
    echo called >> "$TMP_TEST/od-called"
    echo "od: invalid option -- 'A'" >&2
    return 1
  }
  hexdump() {
    echo called >> "$TMP_TEST/hex-called"
    if [ -n "$TEST_BUSYBOX" ]; then "$TEST_BUSYBOX" hexdump "$@"
    else "$TEST_HEXDUMP" "$@"; fi
  }
  printf '\177ELF\002\001\001\000\000\000\000\000\000\000\000\000\002\000\267\000\001\000\000\000' > "$TMP_TEST/arm64"
  printf '\200\000\000\000\000\010%s\010%s\000\000\000\001' 12345678 abcdef01 > "$TMP_TEST/vn"
  fsr_opera_elf "$TMP_TEST/arm64" arm64 || exit 1
  fsr_probe_vn_reply "$TMP_TEST/vn" abcdef01 12345678 || exit 1
  [ ! -e "$TMP_TEST/od-called" ] && [ "$(wc -l < "$TMP_TEST/hex-called")" -eq 2 ]
); then ok "BusyBox hexdump validates Opera ELF and QUIC without GNU od -An"; else fail "BusyBox hexdump"; fi

if (
  FSR_CONF="$TMP_TEST/geo.conf"
  printf 'OPERA_SCOPE="a?ll"\nOPERA_VIA_WARP="0!"\n' > "$FSR_CONF"
  fsr_load_conf
  [ "$OPERA_SCOPE:$OPERA_VIA_WARP" = geo:1 ] || exit 1
  fsr_set_conf OPERA_SCOPE all && fsr_set_conf OPERA_VIA_WARP 0 || exit 1
  if fsr_set_conf OPERA_SCOPE both || fsr_set_conf OPERA_VIA_WARP 2; then exit 1; fi
  fsr_load_conf
  [ "$OPERA_SCOPE:$OPERA_VIA_WARP" = all:0 ] || exit 1
  list="$TMP_TEST/geo.list"
  printf '# comment\nStore.Supercell.com # name\nstore.supercell.com\n' > "$list"
  [ "$(fsr_geo_domains "$list")" = store.supercell.com ] || exit 1
  for bad in 127.0.0.1 foo..bar -x.test example.com:80 '1.2.3.4/8' 'two names.test'; do
    echo "$bad" > "$list"
    if fsr_geo_domains "$list"; then exit 1; fi
  done
  echo chatgpt.com > "$list"
  fsr_geo_domains "$list" | grep -qx chatgpt.com
); then ok "Opera geo scope, strict settings and host lists"; else fail "Opera geo settings"; fi

if (
  . "$ROOT_DIR/scripts/opera-proxy.sh"
  FSR_RUN="$TMP_TEST/opera-endpoints"
  mkdir "$FSR_RUN" || exit 1
  for addr in '127.0.0.1:443' '172.16.0.3:80' '10.1.2.3:443' '169.254.169.254:80' \
              '45.60.12.34:443 extra' '045.60.12.34:443' '45.60.12.34:99999' '0.0.0.0/0' '45.60.12.999:443'; do
    if fsr_opera_endpoint "Selected endpoint address: $addr"; then exit 1; fi
  done
  if fsr_opera_endpoint "Discovered endpoints: 45.60.12.34:443" ||
     fsr_opera_endpoint "SOCKS   : untrusted Selected endpoint address: 45.60.12.34:443"; then exit 1; fi
  [ "$(fsr_opera_endpoint 'MAIN : INFO Selected endpoint address: 45.60.12.34:443')" = 45.60.12.34 ] || exit 1
  printf '%s\n' 'MAIN    : 2026/12/27 21:12:36 main.go:1026: INFO     Selected endpoint address: 45.60.12.34:443' | fsr_opera_capture >/dev/null
  grep -qx '45.60.12.34' "$FSR_RUN/opera-endpoint" &&
    grep -qx 'Selected endpoint' "$FSR_RUN/opera-last.log" &&
    ! grep -Fq 45.60.12.34 "$FSR_RUN/opera-last.log"
); then ok "Opera endpoint allowlist and private capture"; else fail "Opera endpoint safety"; fi

if (
  . "$ROOT_DIR/scripts/opera-proxy.sh"
  rules="1485: from all to 45.60.12.34/32 iif lo lookup 196
1485: from all to 77.111.244.0/22 iif lo lookup 196
1485: from all to 185.26.182.0/24 iif br0 lookup 196"
  fsr_service_rule_live 196 "$rules" 45.60.12.34 || exit 1
  fsr_service_rule_live 196 "$rules" 77.111.244.0/22 || exit 1
  if fsr_service_rule_live 196 "$rules" 185.26.182.0/24 ||
     fsr_service_rule_live 199 "$rules" 45.60.12.34 ||
     fsr_service_rule_live 196 "$rules" 77.111.244.0/24; then exit 1; fi
  route="45.60.12.34 dev usque0 scope link src 172.16.0.2 metric 19901"
  fsr_service_route_live "$route" 45.60.12.34 usque0 172.16.0.2 || exit 1
  if fsr_service_route_live "$route" 45.60.12.34 usque0 172.16.0.8 ||
     fsr_service_route_live "$route" 45.60.12.34 opera0 172.16.0.2; then exit 1; fi
  ! fsr_service_route_live "${route%19901}99" 45.60.12.34 usque0 172.16.0.2
); then ok "Opera service ownership requires exact destination, origin, device, source and metric"; else fail "Opera service ownership"; fi

# Test the same stream filter and failure classification used by the daemon.
if (
  . "$ROOT_DIR/scripts/opera-proxy.sh"
  FSR_RUN="$TMP_TEST/opera-log"
  mkdir "$FSR_RUN" || exit 1
  fsr_load_conf
  log="$FSR_RUN/opera-last.log"
  hint="$(printf '%s\n' 'Discovered endpoints: private-fixture. Starting server selection routine' | fsr_opera_capture)"
  [ "$(fsr_opera_failure "$hint" 1)" = endpoints_timeout ] || exit 1
  [ "$(fsr_opera_failure "$hint" 0)" = start_failed ] || exit 1
  hint="$(printf '%s\n' 'listen tcp: bind: address already in use' | fsr_opera_capture)"
  [ "$(fsr_opera_failure "$hint" 0)" = port_busy ] || exit 1
  hint="$(printf '%s\n' 'code=8010' '2026/01/01 10:00:00.801 request failed' | fsr_opera_capture)"
  [ "$(fsr_opera_failure "$hint" 1)" = start_failed ] || exit 1
  hint="$({
    echo 'Starting server selection'
    echo 'discover failed: code=801, password=private-fixture'
    echo 'Authorization: Bearer private-fixture'
    i=0
    while [ "$i" -lt 32 ]; do
      echo 'Discover for country AS returned 0 endpoints on pass #1: private-fixture'
      i=$((i+1))
    done
    echo 'Init complete. token=private-fixture'
  } | fsr_opera_capture)"
  [ "$(fsr_opera_failure "$hint" 1)" = region_unavailable ] || exit 1
  [ "$(wc -l < "$log")" -eq 30 ] && ! grep -Fq private-fixture "$log" || exit 1
  fsr_warp_state opera-last-reason 'region_unavailable AS' || exit 1
  fsr_opera_status | "$TEST_JQ" -e '.last_reason=="region_unavailable" and .last_region=="AS"
    and (.log_tail | length)==8 and (.log_tail[-1] | contains("Init complete"))' >/dev/null || exit 1
  printf '%s\n' 'password=private-fixture' 'Init complete. <script>private-fixture</script>' > "$log"
  echo 'bad"reason secret' > "$FSR_RUN/opera-last-reason"
  fsr_opera_status | "$TEST_JQ" -e '.last_reason=="" and .last_region=="" and .log_tail==[]' >/dev/null
); then ok "Opera safe tail, 30/8 limits and 801, bind, timeout and early exit reasons"; else fail "Opera launch diagnostics"; fi

# Check the numeric signal used by selfcheck actions, independent of translations.
if (
  TMP_TSV="$TMP_TEST/diagnostic.tsv"
  _ts=00:00:00
  jq() { "$TEST_JQ" "$@"; }
  sed -n '/^_json_out=/,/^.*< "\$TMP_TSV")"$/p' "$ROOT_DIR/scripts/selfcheck.sh" > "$TMP_TEST/report.sh"
  for rules_cnt in 0 10; do
    printf 'routes\twarn\tRoutes\t%s rules, default=0\tCheck\n' "$rules_cnt" > "$TMP_TSV"
    . "$TMP_TEST/report.sh"
    printf '%s\n' "$_json_out" | jq -e --argjson n "$rules_cnt" \
      '.checks[0] | .id=="routes" and .status=="warn" and .rules_count==$n' >/dev/null || exit 1
  done
  html="$ROOT_DIR/www/index.html"
  sed -n '/id="scModal"/,/id="scCopy"/p' "$html" > "$TMP_TEST/dialog"
  for act in sc_opera_install sc_opera_enable sc_warp_probe; do
    grep -Fq "data-act=\"$act\"" "$TMP_TEST/dialog" || exit 1
  done
  grep -Fq 'id="operaStep" role="status"' "$html" && grep -Fq '<details id="operaLog"' "$html"
); then ok "Selfcheck zero-rule signal, recovery actions and Opera progress region"; else fail "Selfcheck recovery"; fi

# A posted name is never repaired by stripping characters. Legacy mixed-case
# hostnames in a hand-edited configuration still pin the same DNS name.
if (
  FSR_CONF="$TMP_TEST/sni.conf"
  label="$(printf '%063d' 0)"
  max="$label.$label.$label.example.$(printf '%049d' 0).com"
  [ "${#max}" = 253 ] || exit 1
  for name in www.google.com ya.ru vk.com a-b.c2.example xn--e1afmkfd.xn--p1ai "$max"; do
    fsr_valid_sni "$name" || exit 1
  done
  for name in '' . -a.com a-.com a.-b.com a.b-.org a..com a.com. a_com localhost \
    127.0.0.1 'a.com:443' 'a.com -s b' 'a.com/path' 'Www.example' "$label".a."$max" "${label}x.org"; do
    if fsr_valid_sni "$name"; then exit 1; fi
  done
  echo 'USQUE_SNI = "Old.Example"' > "$FSR_CONF"
  fsr_load_conf
  [ "$USQUE_SNI" = old.example ] || exit 1
  if fsr_set_conf USQUE_SNI 'a!.com'; then exit 1; fi
  fsr_set_conf USQUE_SNI vk.com && fsr_load_conf && [ "$USQUE_SNI" = vk.com ] || exit 1
  fsr_set_conf USQUE_SNI '' && fsr_load_conf && [ -z "$USQUE_SNI" ]
); then ok "Strict WARP SNI domain, label and configuration checks"; else fail "WARP SNI validation"; fi

if (
  FSR_RUN="$TMP_TEST/sni-run"
  mkdir "$FSR_RUN" || exit 1
  USQUE_SNI=""
  fsr_warp_sni && [ -z "$WARP_SNI" ] || exit 1
  fsr_warp_state usque-sni ya.ru && fsr_warp_sni && [ "$WARP_SNI" = ya.ru ] || exit 1
  USQUE_SNI=vk.com
  fsr_warp_sni && [ "$WARP_SNI" = vk.com ] || exit 1
  USQUE_SNI=""
  printf 'edge.example' > "$FSR_RUN/usque-sni"
  fsr_warp_sni && [ "$WARP_SNI" = edge.example ] || exit 1
  for bad in 'ya.ru\nvk.com\n' 'ya.ru\n\n' 'bad/name' 'ya.ru\000' 'ya.ru -s vk.com'; do
    printf '%b' "$bad" > "$FSR_RUN/usque-sni"
    fsr_warp_sni && [ -z "$WARP_SNI" ] || exit 1
  done
  rm -f "$FSR_RUN/usque-sni"
  echo ya.ru > "$FSR_RUN/other"
  if ln -s "$FSR_RUN/other" "$FSR_RUN/usque-sni" 2>/dev/null && [ -L "$FSR_RUN/usque-sni" ]; then
    fsr_warp_sni && [ -z "$WARP_SNI" ] || exit 1
  fi
); then ok "Manual WARP SNI wins over a private single-line override"; else fail "WARP SNI priority"; fi

# Observe the real arguments, not the preference awaiting an asynchronous restart.
if (
  FSR_RUN="$TMP_TEST/sni-pid"
  proc="$FSR_RUN/proc"
  mkdir -p "$proc/43211" || exit 1
  FSR_LIB="$ROOT_DIR/scripts/lib.sh"
  sed "s|/proc/|$proc/|g" "$FSR_LIB" > "$FSR_RUN/lib.sh"
  . "$FSR_RUN/lib.sh"
  FSR_PLATFORM=openwrt
  USQUE_SNI=vk.com
  kill() { [ "$*" = '-0 43211' ]; }
  echo 43211 > "$FSR_RUN/usque.pid"
  args="$proc/43211/cmdline"
  printf '%s\0' "$FSR_USQUE_BIN" -c "$FSR_RUN/usque-profile.json" nativetun -S \
    --on-connect "$FSR_USQUE_DIR/on-connect.sh" > "$args"
  [ "$(fsr_warp_active_sni)" = consumer-masque.cloudflareclient.com ] || exit 1
  printf '%s\0' -s ya.ru >> "$args"
  [ "$(fsr_warp_active_sni)" = ya.ru ] || exit 1
  printf '%s\0' -s vk.com >> "$args"
  if fsr_warp_active_sni; then exit 1; fi
  printf '%s\0' "$FSR_USQUE_BIN" -c /other/config.json nativetun -s foreign.example > "$args"
  if fsr_warp_active_sni; then exit 1; fi
  echo 43212 > "$FSR_RUN/usque.pid"
  ! fsr_warp_active_sni
); then ok "Active SNI requires an unambiguous FSR-owned running process"; else fail "WARP SNI observation"; fi

# Only fixed exit modes, region codes and fallback policies are persistent.
if (
  FSR_CONF="$TMP_TEST/exit.conf"
  : > "$FSR_CONF"
  fsr_load_conf
  [ "$WARP_EXIT_MODE:$WARP_EXIT_COUNTRY:$WARP_EXIT_FALLBACK" = auto::usque ] || exit 1
  fsr_set_conf WARP_EXIT_MODE vpngate && fsr_set_conf WARP_EXIT_COUNTRY JP &&
    fsr_set_conf WARP_EXIT_FALLBACK opera || exit 1
  fsr_load_conf
  [ "$WARP_EXIT_MODE:$WARP_EXIT_COUNTRY:$WARP_EXIT_FALLBACK" = vpngate:JP:opera ] || exit 1
  for bad in jp 'JP ' 'JP/' 'J*' 'J-P' 'JP;id' 'USA'; do
    if fsr_set_conf WARP_EXIT_COUNTRY "$bad"; then exit 1; fi
  done
  if fsr_set_conf WARP_EXIT_MODE ovpn || fsr_set_conf WARP_EXIT_FALLBACK unsafe; then exit 1; fi
  printf 'WARP_EXIT_COUNTRY="J!P"\nWARP_EXIT_MODE="w!g"\n' > "$FSR_CONF"
  fsr_load_conf
  [ "$WARP_EXIT_MODE:$WARP_EXIT_COUNTRY" = auto: ]
); then ok "WARP exit defaults and strict literal config"; else fail "WARP exit configuration"; fi

if (
  . "$ROOT_DIR/scripts/warp-country.sh"
  FSR_RUN="$TMP_TEST/exit-run"
  fsr_ensure_run_dir || exit 1
  jq() { "$TEST_JQ" "$@"; }
  fsr_warp_link_up() { return 0; }
  curl() {
    printf '%s\n' "$*" >> "$FSR_RUN/calls"
    case "$*" in *--interface*) return 28 ;; esac
    while [ "$1" != -o ]; do shift; done
    cp "$FSR_RUN/fixture" "$2"
  }
  {
    echo '*vpn_servers'
    echo '#HostName,IP,Score,Ping,Speed,CountryLong,CountryShort,NumVpnSessions,Uptime,TotalUsers,TotalTraffic,LogType,Operator,Message,OpenVPN_ConfigData_Base64'
    for entry in 1:30:4 2:10:0 3:50:4 4:40:1 5:50:2 6:20:1 7:20:0; do
      index="${entry%%:*}"; rest="${entry#*:}"
      printf 'a,8.8.8.%s,9,1,%s,Japan,JP,%s,0,0,0,0,0,0,Y2xpZW50Cg==\r\n' "$index" "${rest%:*}" "${rest#*:}"
    done
    echo 'b,8.8.4.4,1,1,99,US,US,1,0,0,0,0,0,0,Y2xpZW50Cg=='
    echo 'x,8.8.4.5,1,1,99,France,FR,1,0,0,0,0,0,0,'
    echo 'x,8.8.4.6,1,1,99,France,FR,1,0,0,0,0,0,0,<unsafe>'
    # A valid catalogue above the old 2 MiB cap, with ignored malformed rows.
    awk 'BEGIN {s="x"; for(i=0;i<13;i++) s=s s; for(i=0;i<260;i++) print s}'
    echo '*'
  } > "$FSR_RUN/fixture"
  fsr_gate_refresh || exit 1
  [ "$(grep -c -- '--connect-timeout 8 -m 30 --max-filesize 4194304' "$FSR_RUN/calls")" -eq 2 ] &&
    grep -q -- "--interface $USQUE_IFACE" "$FSR_RUN/calls" &&
    [ "$(wc -l < "$FSR_RUN/calls")" -eq 2 ] || exit 1
  fsr_gate_countries | jq -e '.time>0 and .countries==[{"cc":"JP","count":7},{"cc":"US","count":1}]' >/dev/null || exit 1
  jq -e '.countries[] | select(.cc=="JP") | [.servers[].ip]==["8.8.8.5","8.8.8.3","8.8.8.4","8.8.8.1","8.8.8.7","8.8.8.6"]' \
    "$FSR_RUN/vpngate-cache.json" >/dev/null || exit 1
  WARP_EXIT_COUNTRY=JP
  WARP_EXIT_MODE=vpngate
  fsr_warp_cli_installed() { return 0; }
  fsr_exit_prepare_boot && [ "$FSR_GATE_READY" = 1 ] && grep -q '^# FSR-VPNGate 8.8.8.5' "$FSR_RUN/warp-gate-0.ovpn" &&
    grep -q '^client' "$FSR_RUN/warp-gate-5.ovpn" && [ ! -e "$FSR_RUN/warp-gate-6.ovpn" ] || exit 1
  WARP_EXIT_COUNTRY=US
  fsr_gate_files "$FSR_RUN" && grep -Fqx '# FSR-VPNGate 8.8.4.4' "$FSR_RUN/warp-gate-0.ovpn" || exit 1
  for n in 1 2 3 4 5; do [ ! -e "$FSR_RUN/warp-gate-$n.ovpn" ] || exit 1; done
  fsr_gate_clear "$FSR_RUN" && [ ! -e "$FSR_RUN/warp-gate-0.ovpn" ] || exit 1
  prev="$(cat "$FSR_RUN/vpngate-cache.json")"
  sed '$d' "$FSR_RUN/fixture" > "$FSR_RUN/partial"
  # Simulate a curl that did not enforce max-filesize. Even a complete
  # oversized result with a new valid entry must leave the old cache intact.
  cat "$FSR_RUN/partial" "$FSR_RUN/partial" > "$FSR_RUN/fixture"
  echo '*' >> "$FSR_RUN/fixture"
  if fsr_gate_refresh; then exit 1; fi
  [ "$prev" = "$(cat "$FSR_RUN/vpngate-cache.json")" ] || exit 1
  mv "$FSR_RUN/partial" "$FSR_RUN/fixture"
  if fsr_gate_refresh; then exit 1; fi
  [ "$prev" = "$(cat "$FSR_RUN/vpngate-cache.json")" ]
); then ok "VPN Gate transfer limits, ranking, six profiles, cleanup and intact cache on size/truncation errors"; else fail "VPN Gate cache"; fi

if (
  FSR_RUN="$TMP_TEST/exit-pid"; FSR_PLATFORM=openwrt
  mkdir -p "$FSR_RUN/proc/44331" || exit 1
  sed "s|/proc/|$FSR_RUN/proc/|g" "$ROOT_DIR/scripts/lib.sh" > "$FSR_RUN/lib.sh"
  . "$FSR_RUN/lib.sh"
  FSR_PLATFORM=openwrt
  kill() { [ "$*" = '-0 44331' ]; }
  echo 44331 > "$FSR_RUN/usque.pid"
  target="$FSR_RUN/proc/44331/cmdline"
  printf '%s\0' "$FSR_SBIN/warp-cli" -config "$FSR_USQUE_DIR/config.json" -sni edge.example > "$target"
  if fsr_warp_cli_running; then exit 1; fi
  printf '%s\0' -tun "$USQUE_IFACE" -status-file "$FSR_RUN/usque-loc" >> "$target"
  if fsr_warp_cli_running; then exit 1; fi
  printf '%s\0' -route-hook "$FSR_SCRIPTS/warp-country.sh" >> "$target"
  printf '%s\0' -ovpn-route auto -timeout 20s -ovpn "$FSR_RUN/warp-gate-0.ovpn" -ovpn "$FSR_RUN/warp-gate-1.ovpn" >> "$target"
  fsr_warp_cli_running && fsr_warp_running true && [ "$(fsr_warp_active_sni)" = edge.example ] || exit 1
  . "$ROOT_DIR/scripts/warp-country.sh"
  fsr_exit_owner 44331 || exit 1
  # A slow service restart counts towards the apply budget. A new PID
  # and valid link must not cause a late success near automatic rollback.
  (
    WARP_EXIT_MODE=auto
    awk() { echo 1000; }
    fsr_warp_process_pid() { echo 223; }
    fsr_warp_link_up() { return 0; }
    fsr_warp_cli_running() { return 1; }
    fsr_awg_running() { return 1; }
    fsr_exit_wait 222 960 && ! fsr_exit_wait 222 952
  ) || exit 1
  if fsr_exit_owner 44332; then exit 1; fi
  cp "$target" "$target.good"
  for opt in -tun --tun -status-file -route-hook -config -sni -ovpn-route; do
    cp "$target.good" "$target"
    printf '%s\0' "$opt" other >> "$target"
    if fsr_warp_running true; then exit 1; fi
  done
  printf '%s\0' "$FSR_SBIN/warp-cli" -awg -config "$FSR_USQUE_DIR/awg.json" \
    -tun "$USQUE_IFACE" -status-file "$FSR_RUN/usque-loc" -route-hook "$FSR_SCRIPTS/warp-country.sh" > "$target"
  fsr_awg_running && fsr_warp_running true && fsr_exit_owner 44331 &&
    [ "$(fsr_warp_active_transport)" = awg ] || exit 1
  if fsr_warp_cli_running || fsr_warp_active_sni; then exit 1; fi
  printf '%s\0' -config other >> "$target"
  if fsr_warp_running true || fsr_awg_running || fsr_exit_owner 44331; then exit 1; fi
  printf '%s\0' /other/warp-cli -tun "$USQUE_IFACE" > "$target"
  ! fsr_warp_running true
); then ok "Owned permanent warp-cli PID, preview and foreign process isolation"; else fail "warp-cli PID ownership"; fi

# Package inventory is read-only. Never turn an empty name into a global upgrade.
if (
  events="$TMP_TEST/packages"
  apk() {
    echo "$*" >> "$events"
    case "$*" in
      '--print-arch') echo mipsel_24kc ;;
      'info -e smartdns'|update|'add jq'|'upgrade smartdns') return 0 ;;
      'list --manifest smartdns') printf 'smartdns-extra 8.0-r1\nsmartdns 1.2-r1\n' ;;
      'list -u smartdns') printf 'smartdns-1.3-r1 aarch64_generic [upgradable from: 1.2-r1]\n' ;;
      *) return 1 ;;
    esac
  }
  opkg() { echo wrong >> "$events"; return 1; }
  fsr_platform_init openwrt
  [ "$FSR_PKG_MGR" = apk ] && [ "$(fsr_detect_arch)" = mipsle ] || exit 1
  fsr_pkg_installed smartdns && [ "$(fsr_pkg_version smartdns)" = 1.2-r1 ] || exit 1
  [ "$(fsr_pkg_available smartdns)" = 1.3-r1 ] || exit 1
  if fsr_pkg_installed absent || fsr_pkg_upgrade '' || fsr_pkg_install '--help' ||
     fsr_pkg_upgrade 'smartdns busybox'; then exit 1; fi
  if grep -Eq '^(wrong|add|upgrade|update)' "$events"; then exit 1; fi
  fsr_pkg_update && fsr_pkg_install jq && fsr_pkg_upgrade smartdns || exit 1
  [ "$(tail -n 3 "$events")" = "$(printf 'update\nadd jq\nupgrade smartdns')" ] || exit 1
  fsr_platform_init keenetic_entware
  [ "$FSR_PKG_MGR" = opkg ] && [ "$(fsr_d2k_service)" = /opt/etc/init.d/S99d2k ] || exit 1
  opkg() {
    case "$*" in
      'list-installed jq') echo 'jq-extra - 9' ;;
      'status smartdns') printf 'Status: deinstall ok not-installed\nVersion: old\n' ;;
      *) return 1 ;;
    esac
  }
  if fsr_pkg_installed jq || fsr_pkg_version smartdns; then exit 1; fi
); then ok "Package manager detection, installed versions and named upgrades"; else fail "Package adapters"; fi

if (
  fsr_platform_init openwrt
  [ "$(fsr_d2k_service)" = /etc/init.d/d2k ] || exit 1
  root="$TMP_TEST/openwrt-d2k"
  mkdir -p "$root/etc/init.d" "$root/tmp/d2k" "$root/opt"
  sed "s|/etc/init.d/d2k|$root/etc/init.d/d2k|g;s|/opt/d2k/|$root/opt/d2k/|g;s|/tmp/d2k/|$root/tmp/d2k/|g" \
    "$ROOT_DIR/scripts/platform.sh" > "$root/platform.sh"
  . "$root/platform.sh"
  if fsr_d2k_present; then exit 1; fi
  echo '{}' > "$root/tmp/d2k/live.json"
  fsr_d2k_present || exit 1
  rm "$root/tmp/d2k/live.json"
  mkdir "$root/opt/d2k"
  fsr_d2k_present || exit 1
  rmdir "$root/opt/d2k"
  printf '#!/bin/sh\nexit 0\n' > "$root/etc/init.d/d2k"
  chmod 755 "$root/etc/init.d/d2k"
  fsr_d2k_present && [ "$(fsr_d2k_controller)" = "$root/etc/init.d/d2k" ]
); then ok "OpenWrt D2K discovery via service, live data or installation"; else fail "OpenWrt D2K discovery"; fi

# Execute the real probe's live-data reader with a fixed clock, including
# searches outside the dashboard's ten visible rows.
sed -n '/^D2K_PHASE_JQ=/,/^}/p; /^site_d2k_state() {/,/^}/p' \
  "$ROOT_DIR/www/cgi-bin/api.cgi" | sed 's|/tmp/d2k/live.json|"$TMP_TEST/live.json"|g' > "$TMP_TEST/d2k-site.sh"
if (
  . "$TMP_TEST/d2k-site.sh"
  fsr_d2k_live() { [ -s "$TMP_TEST/live.json" ]; }
  date() { if [ "$1" = -r ]; then echo "$modified"; else echo 1000; fi; }
  jq() { "$TEST_JQ" $binary "$@"; }
  binary=""
  if "$TEST_JQ" -bn true >/dev/null 2>&1; then binary=-b; fi
  modified=999
  DOM=www.example.org
  jq -n '{searches:([range(12) | {target:"other.example.org"}] +
    [{target:"*.Example.ORG.", phase:"распознаём поток"},
     {target:"WWW.example.org", phase:"Проверяем план"}]),
    boxes:[{bindings:[{target:"www.example.org"}],signals:[{human:"tcp16"}]}]}' > "$TMP_TEST/live.json"
  site_d2k_state
  printf '%s\n' "$D2K_SEARCH" | jq -e '.step==5 and .phase=="Проверяем план"' >/dev/null || exit 1
  [ "$D2K_ST:$D2K_CUT16" = warn:1 ] || exit 1
  for data in '{"searches":[{"target":"Example.Org."}]}' \
    '{"active_searches":[{"domain":"api.WWW.example.org","step":3}]}' \
    '{"active_searches":["www.example.org"]}' '{"active_searches":{"example.org":{"step":2}}}'; do
    printf '%s\n' "$data" > "$TMP_TEST/live.json"
    site_d2k_state
    [ "$D2K_SEARCH" != null ] || exit 1
  done
  modified=940
  site_d2k_state
  [ "$D2K_SEARCH" = null ] || exit 1
  modified=999
  for data in '{' '{}' '{"searches":["www.example.org"]} {}' \
    '{"active_searches":["notwww.example.org","www.example.org.evil","other.example.org","org","/x.www.example.org"]}' \
    '{"active_searches":[],"searches":[{"target":"www.example.org"}]}' \
    '{"searches":[{"target":"www.example.org","active":false},{"target":"example.org","phase":"подтверждено"},{"target":"example.org","step":6},{"target":"example.org","phase":"В очереди"}]}'; do
    printf '%s\n' "$data" > "$TMP_TEST/live.json"
    site_d2k_state
    [ "$D2K_SEARCH" = null ] || exit 1
  done
  rm -f "$TMP_TEST/live.json"
  site_d2k_state
  [ "$D2K_SEARCH:$D2K_ST" = null:skip ]
); then ok "probe_site d2k_searching: active exact, parent and child only, fresh phases and box signals"; else fail "probe_site d2k_searching"; fi

# Run the status block itself, including its defaults. No services or router files.
sed -n '/^  D2K_DEFAULT=/,/^  \[ -n "\$D2K_JSON" \] || D2K_JSON=/p' \
  "$ROOT_DIR/www/cgi-bin/api.cgi" | sed 's|/tmp/d2k/live.json|"$TMP_TEST/live.json"|g' > "$TMP_TEST/d2k-status.sh"
d2k_snapshot() (
  . "$TMP_TEST/d2k-site.sh"
  jq() { "$TEST_JQ" "$@"; }
  cat > "$TMP_TEST/live.json" || exit 1
  fsr_d2k_live() { [ -s "$TMP_TEST/live.json" ]; }
  D2K_CONTROL=false D2K_VER=test D2K_MODE=apply D2K_QUEUE=2000
  D2K_LIVE_AGE=1 D2K_UPDATE=null D2K_PRESENT=true
  . "$TMP_TEST/d2k-status.sh"
  printf '%s\n' "$D2K_JSON"
)

# A target can match more than one predicate. Summaries cover even unranked targets.
if (
  d2k_snapshot <<'JSON' > "$TMP_TEST/traffic" || exit 1
{"confirms":[{},{}],"probes_used":12,"linked":true,"flow_health":[
  {"target":"a.test","moving":2,"idle":1,"in_kBps":2.34,"bytes_in":5},
  {"target":"b.test","stalled":2,"idle":1,"in_kBps":5,"bytes_in":10},
  {"target":"c.test","moving":1,"stalled":1},
  {"target":"d.test","in_kBps":0.21},
  {"target":"e.test","bytes_in":1,"idle":2},
  {"target":"f.test","idle":3,"no_data":2},
  {"target":"g.test","no_data":1,"passive":3},
  {"moving":2,"no_data":1,"passive":2},
  {"stalled":2,"no_data":1,"passive":1},
  {"stalled":1,"no_data":1,"passive":2},
  {"idle":2,"no_data":1,"passive":1},
  {"idle":1,"passive":2},{"idle":1},{},{},{},{"target":"z.test","passive":1},null]}
JSON
  "$TEST_JQ" -se 'select(length==1) | .[0] | .live and .linked and .confirms_count==2 and .probes_used==12 and
    (.flows | .total==17 and .moving==3 and .receiving==2 and .stalled==4 and
     .idle==5 and .no_data==6 and .passive==7 and .in_kbps==7.6 and
     (.top|length)==15 and .top[0].target=="b.test" and
     (all(.top[]; .target!="z.test" and (has("no_data") or has("passive") | not))))' \
    "$TMP_TEST/traffic" >/dev/null
); then ok "D2K snapshot counts six overlapping states before ranking"; else fail "D2K flow states"; fi

if (
  for value in 7 '"7"' '"none"' null; do
    case "$value" in 7|'"7"') expected=7 ;; *) expected=0 ;; esac
    printf '{"confirms":%s}\n' "$value" | d2k_snapshot |
      "$TEST_JQ" -se --argjson expected "$expected" 'select(length==1) | .[0] | .live and .confirms_count==$expected and
        .probes_used==0 and .linked==false and .flows.total==0 and .flows.receiving==0' >/dev/null || exit 1
  done
  for input in '' 'not-json'; do
    printf '%s' "$input" | d2k_snapshot |
      "$TEST_JQ" -se 'select(length==1) | .[0] | .present and .live==false and .confirms_count==0 and .probes_used==0 and
        .linked==false and .flows=={total:0,moving:0,receiving:0,stalled:0,idle:0,
          no_data:0,passive:0,in_kbps:0,top:[]}' >/dev/null || exit 1
  done
); then ok "D2K snapshot normalizes confirmations and defaults offline telemetry"; else fail "D2K snapshot defaults"; fi

# Stale dns.lock recovery must reclaim dead/empty locks without stealing a live lock.
if (
  FSR_RUN="$TMP_TEST/dns-lock-run"
  FSR_ETC="$TMP_TEST/dns-lock-etc"
  FSR_LOG="$FSR_RUN/fsr.log"
  mkdir -p "$FSR_RUN" "$FSR_ETC"
  . "$ROOT_DIR/scripts/dns-lan.sh"
  # Exercise contention deterministically, including on non-Linux test hosts.
  flock() { [ "$*" = "-n 9" ] && [ "$available" = 1 ]; }
  available=0
  if dns_serial touch "$FSR_RUN/ran" || [ -e "$FSR_RUN/ran" ]; then exit 1; fi
  [ -f "$FSR_RUN/dns.flock" ] || exit 1
  available=1
  # Simulate an image without flock and a lost owner directory. A failed
  # marker write must not run the protected action, even without set -e.
  (
    unset -f flock
    host_path=$PATH
    PATH="$FSR_RUN"
    sh() { PATH="$host_path" command sh "$@"; }
    rm() { PATH="$host_path" command rm "$@"; }
    rmdir() { PATH="$host_path" command rmdir "$@"; }
    mkdir() { PATH="$host_path" command mkdir "$@"; }
    action() { : > "$FSR_RUN/ran"; }
    dns_serial action && [ -f "$FSR_RUN/ran" ] || exit 1
    rm "$FSR_RUN/ran"
    mkdir() { PATH="$host_path" command mkdir "$@" && rmdir "$1"; }
    if dns_serial action 2>/dev/null || [ -e "$FSR_RUN/ran" ]; then exit 1; fi
  ) || exit 1
  # 1. Dead PID lock is reclaimed
  mkdir "$FSR_RUN/dns.lock"
  : > "$FSR_RUN/dns.lock/owner.999999"
  ran=0
  dns_serial sh -c 'exit 0' && ran=1
  [ "$ran" = 1 ] && [ ! -e "$FSR_RUN/dns.lock" ] || exit 1
  # 2. Empty abandoned lock dir is reclaimed
  mkdir "$FSR_RUN/dns.lock"
  dns_serial sh -c 'exit 0' || exit 1
  [ ! -e "$FSR_RUN/dns.lock" ] || exit 1
  # 3. Live PID lock is respected (even if aged; no TTL steal while PID is alive)
  sleep 10 &
  holder=$!
  mkdir "$FSR_RUN/dns.lock"
  : > "$FSR_RUN/dns.lock/owner.$holder"
  if dns_serial sh -c 'exit 0'; then
    kill "$holder" 2>/dev/null || :
    wait "$holder" 2>/dev/null || :
    exit 1
  fi
  [ -f "$FSR_RUN/dns.lock/owner.$holder" ] || exit 1
  kill "$holder" 2>/dev/null || :
  wait "$holder" 2>/dev/null || :
  # After holder exits, stale lock is reclaimed
  dns_serial sh -c 'exit 0' && [ ! -e "$FSR_RUN/dns.lock" ] || exit 1
  # 4. smartdns-sync.sh emits -no-cache -no-serve-expired for example.com
  grep -Fq 'domain-rules /example.com/ -no-cache -no-serve-expired' "$ROOT_DIR/scripts/smartdns-sync.sh"
); then ok "dns_serial stale lock recovery and uncached SmartDNS healthcheck rule"; else fail "dns_serial stale lock recovery"; fi

# Keenetic resume: owned mode accepts only FSR entries with a valid initial.
if (
  FSR_ETC="$TMP_TEST/keenetic-etc"; FSR_CONF="$FSR_ETC/fsr.conf"
  FSR_PRESETS="$FSR_ETC/presets"; FSR_USQUE_DIR="$FSR_ETC/usque"; FSR_BACKUP="$FSR_ETC/backup"
  mkdir -p "$FSR_PRESETS" "$FSR_USQUE_DIR" "$FSR_BACKUP/initial"
  printf 'valid\n' > "$FSR_BACKUP/initial/fsr.conf"
  touch "$FSR_ETC/usque.owned" "$FSR_ETC/adopt" "$FSR_ETC/smartdns.conf"
  sed -n '/^fsr_incomplete_check() (/,/^)/p' "$ROOT_DIR/install.sh" > "$TMP_TEST/incomplete.sh"
  . "$TMP_TEST/incomplete.sh"
  fsr_snapshot_valid() { [ -s "$1/fsr.conf" ]; }
  fsr_incomplete_check owned || exit 1
  if fsr_incomplete_check initial; then exit 1; fi
  printf 'foreign\n' > "$FSR_ETC/foreign"
  if fsr_incomplete_check owned; then exit 1; fi
  rm "$FSR_ETC/foreign"
  ln -s /tmp/foreign "$FSR_ETC/link"
  if fsr_incomplete_check owned; then exit 1; fi
  rm "$FSR_ETC/link"
  : > "$FSR_BACKUP/initial/fsr.conf"
  if fsr_incomplete_check owned; then exit 1; fi
); then ok "Keenetic owned resume accepts only FSR entries with valid initial"; else fail "Keenetic owned resume"; fi

# fsr_dns_tcp_query: 2-byte length prefix must match the wire packet for domains of different lengths.
if (
  FSR_RUN="$TMP_TEST/dns-tcp-len"; mkdir -p "$FSR_RUN" || exit 1
  socat() { :; }
  fsr_dns_run() {
    cat > "$FSR_RUN/captured"
    printf '\000\055FS\201\200\000\001\000\001\000\000\000\000\007example\003com\000\000\001\000\001\300\014\000\001\000\001\000\000\000\074\000\004\135\270\330\042'
  }
  for dom in ya.ru openai.com aistudio.google.com; do
    out="$(fsr_dns_tcp_query 127.0.0.1 5354 "$dom")" || exit 1
    [ "$out" = "93.184.216.34" ] || exit 1
    [ -s "$FSR_RUN/captured" ] || exit 1
    if command -v hexdump >/dev/null 2>&1; then
      set -- $(hexdump -v -e '1/1 "%u "' "$FSR_RUN/captured")
    else
      set -- $(od -An -v -tu1 "$FSR_RUN/captured")
    fi
    declared=$(( $1 * 256 + $2 ))
    total=$(wc -c < "$FSR_RUN/captured" | tr -d ' ')
    [ "$total" -eq $((declared + 2)) ] || exit 1
    expected=17; rest=$dom
    while [ -n "$rest" ]; do label=${rest%%.*}; expected=$((expected + 1 + ${#label})); [ "$rest" = "$label" ] && break; rest=${rest#*.}; done
    [ "$declared" -eq "$expected" ] || exit 1
  done
); then ok "fsr_dns_tcp_query 2-byte length matches packet for ya.ru, openai.com, aistudio.google.com"; else fail "fsr_dns_tcp_query length"; fi

# test_ai_providers must use the valid RFC 8484 DoH query for openai.com A.
if grep -Fq 'dns=AAABAAABAAAAAAAABm9wZW5haQNjb20AAAEAAQ' "$ROOT_DIR/www/cgi-bin/api.cgi" &&
   sed -n '/^  test_ai_providers)/,/^  rec_ignore)/p' "$ROOT_DIR/www/cgi-bin/api.cgi" | grep -Fq 'AAABAAABAAAAAAAABm9wZW5haQNjb20AAAEAAQ'; then
  ok "test_ai_providers uses valid RFC 8484 DoH query AAABAAABAAAAAAAABm9wZW5haQNjb20AAAEAAQ"
else fail "test_ai_providers DoH query"; fi

# warp_register must be in the DEFER_HEADERS=1 (deferred headers) action list.
if awk '/^case "\$ACTION" in/{inblk=1; buf=""; next} inblk && /^esac$/{if (buf ~ /warp_register/ && buf ~ /DEFER_HEADERS=0/) {ok=1; exit 0} inblk=0} inblk{buf=buf" "$0} END{exit (ok ? 0 : 1)}' "$ROOT_DIR/www/cgi-bin/api.cgi"; then
  ok "warp_register is in DEFER_HEADERS=1 deferred-headers list"
else fail "warp_register DEFER_HEADERS"; fi

printf '\n=== Test Summary: %d passed, %d failed ===\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
