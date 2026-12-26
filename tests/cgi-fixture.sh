#!/bin/sh
# Shared setup for the standalone updater suite and the isolated Linux suite.
setup_cgi() {
  unset FSR_WWW FSR_SCRIPTS FSR_CONF FSR_PRESETS FSR_BACKUP FSR_PID
  export FSR_SHARE="$box/share" FSR_ETC="$box/etc" FSR_BIN="$box/bin" FSR_RUN="$box/run" FSR_LOG="$box/log"
  mkdir -p "$FSR_SHARE/www/cgi-bin" "$FSR_ETC/presets" "$FSR_BIN" "$FSR_RUN"
  cp -R "$ROOT/scripts" "$FSR_SHARE/"
  cp "$ROOT/www/cgi-bin/api.cgi" "$FSR_SHARE/www/cgi-bin/"
  printf '\nfsr_detect_platform() { echo "$TEST_PLATFORM"; }\n' >> "$FSR_SHARE/scripts/platform.sh"
  export TEST_PLATFORM=openwrt
  FSR_LIB="$FSR_SHARE/scripts/lib.sh"
  . "$FSR_LIB"
  printf 'fixture-token' > "$FSR_RUN/csrf.token"
}

cgi() {
  last_action="$2"
  body="${3:-}"
  printf '%s' "$body" | REQUEST_METHOD="$1" QUERY_STRING="action=$2&lite=1" \
    CONTENT_LENGTH="${#body}" HTTP_HOST=router HTTP_ORIGIN="${origin:-http://router}" \
    HTTP_X_FSR_TOKEN="${token:-}" HTTP_AUTHORIZATION="${bearer:-}" \
    "$FSR_WWW/cgi-bin/api.cgi" > "$box/response"
  sed '1,/^[[:space:]]*$/d' "$box/response" > "$box/json"
  jq -e 'type=="object" and has("ok")' "$box/json" >/dev/null
}
expect_failure() {
  if ! grep -q "^Status: $1 " "$box/response"; then
    echo "Expected HTTP $1 from $last_action" >&2
    jq -c '{ok,code,error}' "$box/json" >&2
    return 1
  fi
  jq -e '.ok==false and (.error|length)>0' "$box/json" >/dev/null
}
confirm_change() {
  token_value="$(jq -er 'select(.ok and .armed) | .arm_token' "$box/json")"
  [ -s "$FSR_RUN/arm.state" ]
  cgi POST confirm_net "{\"token\":\"$token_value\"}"
  jq -e '.ok and .confirmed' "$box/json" >/dev/null
  [ ! -e "$FSR_RUN/arm.state" ]
}
