#!/bin/sh
# FSR v0.2.0 POSIX unit & security test suite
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

# 3. Command injection safety in fsr_load_conf (MUST NOT execute $(...) or backticks)
PWN_MARKER="$TMP_TEST/pwned"
cat > "$FSR_CONF" <<EOF
PROFILE="standard"
EXTERNAL_DNS_IP="\$(touch $PWN_MARKER)"
ROGUE_KEY="evil"
USQUE_TRANSPORT="h2"
EOF
fsr_load_conf
if [ ! -e "$PWN_MARKER" ]; then
  ok "fsr_load_conf does NOT execute command substitution"
else
  fail "Command injection executed via fsr.conf!"
fi

if [ "$PROFILE" = "standard" ] && [ "$USQUE_TRANSPORT" = "h2" ]; then
  ok "fsr_load_conf loads allowlisted keys cleanly"
else
  fail "fsr_load_conf failed to load valid keys (PROFILE=$PROFILE, TRANSPORT=$USQUE_TRANSPORT)"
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

# 8. Check no hardcoded static X-FSR-Token: 1 in api.cgi auth check
if grep -q 'HTTP_X_FSR_TOKEN:-}" != "1"' "$ROOT_DIR/www/cgi-bin/api.cgi"; then
  fail "api.cgi still has static X-FSR-Token == 1 check"
else
  ok "api.cgi uses dynamic CSRF token validation"
fi

printf '\n=== Test Summary: %d passed, %d failed ===\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
