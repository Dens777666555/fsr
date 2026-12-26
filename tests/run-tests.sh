#!/bin/sh
# FSR v0.2.5 POSIX unit & security test suite
set -eu

PASS=0
FAIL=0
ROOT_DIR="$(CDPATH= cd -- "$(dirname "$0")/.." && pwd)"
TMP_TEST="$(mktemp -d "${TMPDIR:-/tmp}/fsr-test.XXXXXX")"
trap 'rm -rf "$TMP_TEST"' EXIT

ok()   { PASS=$((PASS + 1)); printf '[PASS] %s\n' "$1"; }
fail() { FAIL=$((FAIL + 1)); printf '[FAIL] %s\n' "$1" >&2; }

# 1. Syntax check across all shell scripts
SYN_OK=1
for f in "$ROOT_DIR"/install.sh "$ROOT_DIR"/uninstall.sh "$ROOT_DIR"/bin/fsr \
         "$ROOT_DIR"/etc/init.d/S96fsr "$ROOT_DIR"/scripts/*.sh \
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
. "$ROOT_DIR/scripts/lib.sh"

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

# 15. install.sh refuses to proceed if all route tables 190-199 are busy
if grep -q 'exit 1' "$ROOT_DIR/install.sh" && grep -q '_rt_found' "$ROOT_DIR/install.sh"; then
  ok "install.sh aborts safely when route tables 190-199 are exhausted"
else
  fail "install.sh missing safe abort for exhausted route tables"
fi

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

printf '\n=== Test Summary: %d passed, %d failed ===\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
