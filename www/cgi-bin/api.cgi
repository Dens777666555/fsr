#!/bin/sh
# FSR CGI API backend (POSIX / BusyBox ash + Entware jq WITHOUT ONIGURUMA regex!)
PATH=/opt/sbin:/opt/bin:/usr/sbin:/usr/bin:/sbin:/bin
export PATH

FSR_SCRIPTS="$(cd "$(dirname "$0")/../../scripts" && pwd)" || exit 1
FSR_LIB="$FSR_SCRIPTS/lib.sh"
. "$FSR_LIB"
. "$FSR_SCRIPTS/opera-proxy.sh"
. "$FSR_SCRIPTS/warp-country.sh"
fsr_load_conf
fsr_ensure_run_dir || exit 1

ACTION="$(printf '%s' "${QUERY_STRING:-}" | awk -F'&' '{
  for (i=1; i<=NF; i++) {
    split($i, kv, "=");
    if (kv[1] == "action") { print kv[2]; exit }
  }
}')"
[ -n "$ACTION" ] || ACTION="status"
[ "$ACTION" != opera_toggle ] || ACTION=opera_enable

query_param() {
  key="$1"
  printf '%s' "${QUERY_STRING:-}" | awk -F'&' -v k="$key" '{
    for (i=1; i<=NF; i++) {
      split($i, kv, "=");
      if (kv[1] == k) { print kv[2]; exit }
    }
  }'
}

header_json() {
  printf 'Content-Type: application/json; charset=utf-8\r\n'
  printf 'Cache-Control: no-store, no-cache, must-revalidate\r\n'
  printf 'X-Content-Type-Options: nosniff\r\n'
  printf 'X-Frame-Options: DENY\r\n'
  printf 'Referrer-Policy: no-referrer\r\n'
  printf '\r\n'
}

sanitize_text() {
  # Mask secrets, MAC addresses, real IPv6 (NEVER HH:MM:SS timestamps!), and local WAN IPv4
  _wan_ip="$(ip route get 1.1.1.1 2>/dev/null | awk '{for(i=1;i<=NF;i++) if($i=="src") {print $(i+1); exit}}')"
  case "$_wan_ip" in
    10.*|192.168.*|172.1[6-9].*|172.2[0-9].*|172.3[0-1].*|127.*|100.6[4-9].*|'') _wan_ip="" ;;
  esac
  awk -v wan="$_wan_ip" '
    {
      line = $0;
      low = tolower(line);
      if (low ~ /warp[-_]donor|privatekey|presharedkey|publickey|<key>|vpngate-cache|(^|[[:space:]])endpoint[[:space:]]*=/ ||
          index(low, "private_key") > 0 || index(low, "access_token") > 0 || index(low, "secret") > 0 || index(low, "password") > 0 || index(low, "license_key") > 0 || index(low, "authorization:") > 0 || index(low, "cookie:") > 0 || index(low, "bearer ") > 0) {
        print "[REDACTED SECRET LINE]";
        next;
      }
      if (wan != "") {
        while ((pos = index(line, wan)) > 0) {
          line = substr(line, 1, pos - 1) "<WAN_IP>" substr(line, pos + length(wan));
        }
      }
      # Mask MAC addresses xx:xx:xx:xx:xx:xx (mawk-safe, no {m,n})
      gsub(/[0-9A-Fa-f][0-9A-Fa-f]:[0-9A-Fa-f][0-9A-Fa-f]:[0-9A-Fa-f][0-9A-Fa-f]:[0-9A-Fa-f][0-9A-Fa-f]:[0-9A-Fa-f][0-9A-Fa-f]:[0-9A-Fa-f][0-9A-Fa-f]/, "XX:XX:XX:XX:XX:XX", line);
      # Mask real IPv6 addresses (mawk/gawk/BusyBox safe: :: or 4+ hex groups — never HH:MM:SS!)
      gsub(/[0-9A-Fa-f:]*::[0-9A-Fa-f:]*/, "<IPv6>", line);
      gsub(/[0-9A-Fa-f]+:[0-9A-Fa-f]+:[0-9A-Fa-f]+:[0-9A-Fa-f:]+/, "<IPv6>", line);
      print line;
    }
  '
}

# Registration errors often contain signed URLs, tokens, IPs and device
# names. Only render recognized events, never arbitrary diagnostic text.
usque_registration_tail() (
  file="$FSR_RUN/usque-reg.log"
  [ ! -e "$FSR_USQUE_DIR/config.json" ] && [ ! -L "$FSR_USQUE_DIR/config.json" ] &&
    [ -f "$file" ] && [ ! -L "$file" ] && [ -s "$file" ] || exit 0
  echo "--- usque-reg.log (last 12, sanitized) ---"
  tail -c 4096 "$file" 2>/dev/null | tail -n 12 | LC_ALL=C awk '
    NF {
      line=tolower($0)
      if (line ~ /illegal instruction|sigill|exit (status )?132|rc=132/) msg="Illegal instruction (SIGILL, 132)"
      else if (match(line,/(http(\/[12](\.[01])?)?|status( code)?|response code)[ :="]+[45][0-9][0-9]([^0-9]|$)/)) {
        code=substr(line,RSTART,RLENGTH); sub(/[^0-9]$/,"",code)
        msg="HTTP " substr(code,length(code)-2)
      }
      else if (line ~ /no such host|name resolution|failed to resolve/) msg="DNS lookup failed"
      else if (line ~ /timeout|timed out|deadline exceeded/) msg="Connection timeout"
      else if (line ~ /x509|certificate/) msg="TLS certificate error"
      else if (line ~ /tls|handshake/) msg="TLS handshake error"
      else if (line ~ /connection refused/) msg="Connection refused"
      else if (line ~ /connection reset/) msg="Connection reset"
      else if (line ~ /no route to host|network is unreachable/) msg="Network unreachable"
      else if (line ~ /permission denied/) msg="Permission denied"
      else if (line ~ /no space left/) msg="No space left on device"
      else if (line ~ /failed to generate key/) msg="Key generation failed"
      else if (line ~ /failed to enroll/) msg="Key enrollment failed"
      else if (line ~ /failed to (write|save)/) msg="Saving profile failed"
      else if (line ~ /failed to register/) msg="Registration failed"
      else if (line ~ /registering with/) msg="Registering"
      else if (line ~ /enrolling device/) msg="Enrolling device"
      else if (line ~ /successful registration/) msg="Saving profile"
      else msg="[redacted]"
      print msg
    }'
)

build_diag_text() {
  _scope="${1:-fsr}"
  {
    if [ "$_scope" = "fsr" ]; then
      echo "=== FSR Autopilot Diagnostic (FSR & WARP only, sanitized for GitHub) ==="
    else
      echo "=== FSR Full Diagnostic Bundle (Expert, sanitized for GitHub Issues) ==="
    fi
    echo "Generated: $(date '+%Y-%m-%d %H:%M:%S %Z' 2>/dev/null)"
    echo "FSR Version: $FSR_VERSION | Scope: $_scope"
    echo "Model: $(fsr_detect_model)"
    echo "Arch: $(fsr_detect_arch) | RAM: $(fsr_detect_ram_mb) MB | Profile: $PROFILE"
    echo "Uptime: $(cat /proc/uptime 2>/dev/null) | Load: $(cat /proc/loadavg 2>/dev/null)"
    echo "CPU Temp: $(fsr_read_temp_c) C | Disk Temp: $(fsr_read_disk_temp_c) C"
    echo ""
    echo "--- $FSR_CONF ---"
    printf 'platform=%s LAN_IFACE=%s ROUTE_TABLE=%s USQUE_TRANSPORT=%s PROFILE=%s\n' \
      "$FSR_PLATFORM" "$LAN_IFACE" "$ROUTE_TABLE" "$USQUE_TRANSPORT" "$PROFILE"
    echo ""
    echo "--- Processes ---"
    _plist="usque $FSR_HTTPD"
    if [ "$_scope" != fsr ] && fsr_d2k_present; then _plist="$_plist d2kd d2kc d2ktg"; fi
    if [ "$_scope" != fsr ] && [ "$FSR_PLATFORM" != openwrt ]; then _plist="$_plist smartdns"; fi
    for p in $_plist; do
      if [ "$p" = usque ]; then pid="$(fsr_warp_process_pid)"
      else pid="$(pidof "$p" 2>/dev/null | awk '{print $1}')"; fi
      rss="0"
      [ -n "$pid" ] && [ -r "/proc/$pid/status" ] && rss="$(awk '/^VmRSS:/ {print $2 " kB"; exit}' "/proc/$pid/status")"
      echo "  $p: pid=${pid:-stopped} rss=$rss"
    done
    echo ""
    echo "--- usque version & interface ---"
    if fsr_usque_managed; then "$FSR_USQUE_BIN" version 2>/dev/null || echo "usque unavailable"
    else echo "No FSR-managed tunnel"; fi
    ip -4 addr show "${USQUE_IFACE:-usque0}" 2>/dev/null || echo "no ${USQUE_IFACE:-usque0}"
    echo ""
    echo "--- ip rule (table ${ROUTE_TABLE:-199}) ---"
    ip rule show 2>/dev/null | grep -E "lookup ${ROUTE_TABLE:-199}|^15[0-9]{2}:" || true
    echo ""
    echo "--- ip route table ${ROUTE_TABLE:-199} ---"
    ip route show table "${ROUTE_TABLE:-199}" 2>/dev/null || true
    echo ""
    if [ "$FSR_PLATFORM" = openwrt ]; then
      echo "--- nftables (FSR) ---"
      nft list table inet fsr_masque 2>/dev/null || true
    else
      echo "--- iptables counters (masque) ---"
      iptables -L FORWARD -v -n 2>/dev/null | grep -E "usque-masque|fsr-masque" || true
      iptables -t nat -L POSTROUTING -v -n 2>/dev/null | grep -E "usque-masque|fsr-masque" || true
    fi
    echo ""
    echo "--- Last Selfcheck ---"
    [ -r /tmp/fsr-last-selfcheck.json ] && cat /tmp/fsr-last-selfcheck.json || echo "not run yet"
    echo ""
    echo "--- FSR Log (last 60) ---"
    [ -r /tmp/fsr.log ] && tail -n 60 /tmp/fsr.log
    echo ""
    echo "--- usque Log (last 40) ---"
    [ -r /tmp/usque.log ] && tail -n 40 /tmp/usque.log
    usque_registration_tail
    if [ "$_scope" != "fsr" ] && fsr_d2k_present; then
      echo ""
      echo "--- D2K summary (Expert only) ---"
      echo "Version: $(cat /opt/d2k/release-id 2>/dev/null || echo 'n/a')"
      [ -r /opt/d2k/config ] && awk -F= '$1=="MODE" || $1=="QUEUE_NUM"' /opt/d2k/config
      echo ""
      echo "--- D2K Log (last 40) ---"
      [ -r /opt/d2k/log/d2kd.log ] && tail -n 30 /opt/d2k/log/d2kd.log
      [ -r /opt/d2k/log/service.log ] && tail -n 15 /opt/d2k/log/service.log
    fi
  } 2>&1 | sanitize_text
}

# Send headers only after method, CSRF and update-lock checks have passed.
DEFER_HEADERS=1

response_headers() {
  [ "$DEFER_HEADERS" = 1 ] || return 0
  [ -z "${1:-}" ] || printf 'Status: %s\r\n' "$1"
  header_json
}

api_error() {
  response_headers "$1"
  # These writes reach api_error only after method and CSRF validation.
  case "$ACTION" in
    opera_enable|opera_region|opera_scope|opera_geo_add|opera_auto_fallback|opera_install)
      jq -cn --arg code "$2" --arg error "$3" --argjson opera "$(fsr_opera_status)" \
        '{ok:false,code:$code,error:$error,opera:$opera}' ;;
    *) jq -cn --arg code "$2" --arg error "$3" '{ok:false,code:$code,error:$error}' ;;
  esac
  exit 0
}

read_post_body() {
  len="${CONTENT_LENGTH:-0}"
  case "$len" in ''|*[!0-9]*) len=0 ;; esac
  if [ "$len" -gt 16384 ]; then
    printf '{"ok":false,"error":"Payload too large (max 16KB)"}\n'
    exit 0
  fi
  if [ "$len" -gt 0 ]; then
    head -c "$len" 2>/dev/null || dd bs="$len" count=1 2>/dev/null
  fi
}

require_post_csrf() {
  if [ "${REQUEST_METHOD:-GET}" != "POST" ]; then
    response_headers "405 Method Not Allowed"
    printf '{"ok":false,"error":"POST required"}\n'
    exit 0
  fi
  # Check payload size cap in main process (outside subshell!)
  _clen="${CONTENT_LENGTH:-0}"
  case "$_clen" in ''|*[!0-9]*) _clen=0 ;; esac
  if [ "$_clen" -gt 16384 ]; then
    response_headers "413 Payload Too Large"
    printf '{"ok":false,"error":"Payload too large (max 16KB)"}\n'
    exit 0
  fi
  # Validate Origin header against Host if present (blocks cross-site requests from external web pages)
  if [ -n "${HTTP_ORIGIN:-}" ] && [ -n "${HTTP_HOST:-}" ]; then
    _orig_host="$(printf '%s' "$HTTP_ORIGIN" | sed 's|^https\?://||;s|/.*$||')"
    if [ "$_orig_host" != "$HTTP_HOST" ]; then
      response_headers "403 Forbidden"
      printf '{"ok":false,"error":"Cross-origin request blocked"}\n'
      exit 0
    fi
  fi
  # uhttpd forwards Authorization to CGI but omits arbitrary X-* headers.
  if [ "$FSR_PLATFORM" = openwrt ] && [ -z "${HTTP_X_FSR_TOKEN:-}" ]; then
    case "${HTTP_AUTHORIZATION:-}" in
      "Bearer "*) HTTP_X_FSR_TOKEN="${HTTP_AUTHORIZATION#Bearer }" ;;
    esac
  fi
  # sendBeacon cannot set custom headers. Only confirm_net accepts a
  # JSON beacon with BOTH the CSRF token and the per-change token.
  if [ "$ACTION" = confirm_net ]; then
    CONFIRM_BODY="$(read_post_body)"
    if [ -z "${HTTP_X_FSR_TOKEN:-}" ] && [ -z "${HTTP_AUTHORIZATION:-}" ]; then
      case "${CONTENT_TYPE:-}" in
        application/json|application/json\;*)
          HTTP_X_FSR_TOKEN="$(printf '%s' "$CONFIRM_BODY" | jq -ser '
            select(length==1) | .[0] | select(type=="object" and .beacon==true) |
            .csrf_token | select(type=="string" and length>0 and length<129 and
              (explode|all(.>=33 and .<=126)))' 2>/dev/null)" || HTTP_X_FSR_TOKEN="" ;;
      esac
    fi
  fi
  _expected="$(fsr_ensure_csrf_token)"
  if [ -z "${HTTP_X_FSR_TOKEN:-}" ] || [ "$HTTP_X_FSR_TOKEN" != "$_expected" ]; then
    response_headers "403 Forbidden"
    printf '{"ok":false,"error":"Invalid or expired CSRF token — reload page"}\n'
    exit 0
  fi
}

arm_rollback() {
  _cp_id="$1"
  if [ -n "$_cp_id" ] && [ -x "$FSR_SCRIPTS/rollback-arm.sh" ]; then
    "$FSR_SCRIPTS/rollback-arm.sh" arm "$_cp_id" 60 "${2:-}" 2>/dev/null || echo ""
  fi
}

# Read operations and confirmation must remain reachable during an update.
# Default to a protected write so new POST actions cannot silently opt out.
authorize_action() {
  case "$ACTION" in
    status|backups|lan_devices|ports_scan|d2k_issue_report|opera_status) return 0 ;;
    presets) [ "${REQUEST_METHOD:-GET}" = POST ] || return 0 ;;
  esac
  require_post_csrf
  case "$ACTION" in
    selfcheck|probe_site|diag_export|check_all_updates|confirm_net|detect_dns|\
    test_ai_providers|smartdns_update_check|d2k_update_check) return 0 ;;
  esac
  fsr_begin_operation && return 0
  api_error "409 Conflict" updater_busy "A component update is in progress. Try again later."
}

# Transfer ownership to the worker until the service command actually exits.
run_locked_background() {
  (
    trap '' HUP
    trap 'fsr_update_unlock' 0
    trap 'exit 1' INT TERM
    "$@"
  ) </dev/null >/dev/null 2>&1 &
  trap - 0 HUP INT TERM
}

restart_panel_later() {
  sleep 1
  "$FSR_INIT" restart
}

require_checkpoint_and_arm() {
  _cp="$(fsr_auto_checkpoint "$1")" || _cp=""
  _atok=""
  if [ -n "$_cp" ]; then _atok="$(arm_rollback "$_cp" "${2:-}")"; fi
  if [ -z "$_cp" ]; then
    api_error "500 Internal Server Error" backup_failed "Could not create a restore point. Check free disk space. Change canceled."
  fi

  if [ -z "$_atok" ]; then
    api_error "500 Internal Server Error" arm_failed "Could not start the automatic rollback timer. Change canceled."
  fi
}

proc_info_json() {
  _proc_pid=""
  case "$1" in
    "$FSR_HTTPD")
      if fsr_pid_running "$FSR_PID" panel; then _proc_pid="$_fsr_pid"; fi ;;
    smartdns)
      if [ "$FSR_DNS_STATE" = owned ] && fsr_pid_running "$FSR_RUN/smartdns.pid" smartdns; then
        _proc_pid="$_fsr_pid"
      fi ;;
    usque)
      # Keep one logical slot for MASQUE, the exit client or warp-cli -awg.
      _proc_pid="$(fsr_warp_process_pid)" || _proc_pid="" ;;
    opera-proxy)
      if [ -f "$FSR_RUN/opera-proxy.pid" ] && fsr_opera_owned; then _proc_pid="$_op_pid"; fi ;;
    hev-socks5-tunnel)
      if [ -f "$FSR_RUN/opera-tun.pid" ] && fsr_hev_owned; then _proc_pid="$_hev_pid"; fi ;;
    d2kd|d2kc|d2ktg)
      _proc_pid="$(pidof "$1" 2>/dev/null | awk '{print $1}')" ;;
    *) return 1 ;;
  esac
  case "$_proc_pid" in ''|0*|1|*[!0-9]*) _proc_pid="" ;; esac
  # One read, including for lite polls. Keep rss_mb for older panels but
  # sum the original KiB on the client. A process can disappear mid-poll.
  if [ -n "$_proc_pid" ] && [ -r "/proc/$_proc_pid/status" ] &&
     LC_ALL=C awk -v name="$1" -v pid="$_proc_pid" '
       $1=="VmRSS:" && $2~/^[0-9]+$/ {
         printf "{\"name\":\"%s\",\"running\":true,\"pid\":%s,\"rss_mb\":%.1f,\"rss_kb\":%.0f}", name,pid,$2/1024,$2
         seen=1; exit
       }
       END { if (!seen) exit 1 }
     ' "/proc/$_proc_pid/status" 2>/dev/null; then
    return 0
  fi
  printf '{"name":"%s","running":false,"pid":0,"rss_mb":0,"rss_kb":0}' "$1"
}

processes_json() {
  set -- "$FSR_HTTPD" smartdns opera-proxy hev-socks5-tunnel
  if [ "$D2K_PRESENT" = true ]; then set -- d2kd d2kc d2ktg "$@"; fi
  printf '['
  proc_info_json usque
  for _proc do
    printf ','
    proc_info_json "$_proc"
  done
  printf ']'
}

list_entries_json() {
  file="$1"
  if [ ! -r "$file" ]; then
    echo '[]'
    return
  fi
  awk '
    {
      raw = $0;
      sub(/\r$/, "", raw);
      ip = raw; sub(/#.*/, "", ip); gsub(/[ \t]+/, "", ip);
      if (length(ip) == 0) next;
      cmt = "";
      idx = index(raw, "#");
      if (idx > 0) {
        cmt = substr(raw, idx + 1);
        sub(/^[ \t]+/, "", cmt);
        sub(/[ \t]+$/, "", cmt);
      }
      printf "%s\t%s\n", ip, cmt;
    }
  ' "$file" | jq -Rs 'split("\n") | map(select(length > 0) | split("\t") | {ip: .[0], comment: (.[1] // "")})' 2>/dev/null || echo '[]'
}

# The updater keeps its own state while the D2K traffic engine restarts.
# Read one complete object. Do not coalesce last_ok with // (false is meaningful).
read_d2k_update() {
  D2K_VER=""
  D2K_UPDATE=null
  D2K_PRESENT=false
  fsr_d2k_present || return 0
  D2K_PRESENT=true
  D2K_VER="$(cat /opt/d2k/release-id 2>/dev/null | tr -d '\r\n')"
  [ -r /opt/d2k/state/update.json ] || return 0
  D2K_UPDATE="$(jq -cse '
    select(length==1) | .[0] | select(type=="object")
    | if (.latest | type)=="object" then
        .latest.notes |= (
          if type=="array" then map(select(type=="string")) | join("\n")
          elif type=="string" then . else "" end | .[:512])
      else . end
    | if (.last_message | type)=="string" then .last_message |= .[:2048] else . end
    | select((tojson | utf8bytelength) < 65536)
  ' /opt/d2k/state/update.json 2>/dev/null)" || D2K_UPDATE=null
}

# Explicit checks may refresh D2K's state on disk. Serve the cached status
# while another component owns the reservation or D2K itself is installing.
check_d2k_update() {
  read_d2k_update
  D2K_SUPPORTED=false
  D2K_FAILED=false
  D2K_CAN_INSTALL=false
  [ "$D2K_PRESENT" = true ] || return 0
  if _controller="$(fsr_d2k_controller)"; then D2K_CAN_INSTALL=true; fi
  if [ -x /opt/d2k/d2k-update.sh ]; then
    set -- /opt/d2k/d2k-update.sh check
  elif [ "$D2K_CAN_INSTALL" = true ]; then
    set -- "$_controller" update-check
  else
    return 0
  fi
  D2K_SUPPORTED=true
  if fsr_begin_operation; then
    "$@" </dev/null >/dev/null 2>&1 || D2K_FAILED=true
    read_d2k_update
    fsr_update_unlock
    trap - 0 HUP INT TERM
  fi
  [ "$D2K_UPDATE" != null ] || D2K_FAILED=true
  return 0
}

# Keep rate baselines separate so a channel switch cannot mix byte counts.
read_tunnel_rates() {
  PREV_FILE="$2"
  RX_NOW=0; TX_NOW=0
  if [ "$3" = true ]; then
    [ -r "/sys/class/net/$1/statistics/rx_bytes" ] && RX_NOW="$(cat "/sys/class/net/$1/statistics/rx_bytes" 2>/dev/null || echo 0)"
    [ -r "/sys/class/net/$1/statistics/tx_bytes" ] && TX_NOW="$(cat "/sys/class/net/$1/statistics/tx_bytes" 2>/dev/null || echo 0)"
  fi
  PREV_UP=""
  PREV_RX=0; PREV_TX=0
  if [ -r "$PREV_FILE" ]; then
    PREV_UP="$(awk '/^UP / {print $2; exit}' "$PREV_FILE")"
    PREV_RX="$(awk '/^RX / {print $2; exit}' "$PREV_FILE")"
    PREV_TX="$(awk '/^TX / {print $2; exit}' "$PREV_FILE")"
  fi

  printf 'UP %s\nRX %s\nTX %s\n' "$NOW_UP" "$RX_NOW" "$TX_NOW" > "$PREV_FILE.tmp.$$" && mv "$PREV_FILE.tmp.$$" "$PREV_FILE"

  DL_MBPS="0.00"; UL_MBPS="0.00"
  if [ -n "$PREV_UP" ]; then
    DL_MBPS="$(awk -v n="$NOW_UP" -v p="$PREV_UP" -v r1="$RX_NOW" -v r0="${PREV_RX:-0}" '
      BEGIN {
        dt = n - p;
        if (dt > 0.2 && r1 >= r0) printf "%.2f", ((r1 - r0) * 8) / (dt * 1000000);
        else printf "0.00";
      }')"
    UL_MBPS="$(awk -v n="$NOW_UP" -v p="$PREV_UP" -v t1="$TX_NOW" -v t0="${PREV_TX:-0}" '
      BEGIN {
        dt = n - p;
        if (dt > 0.2 && t1 >= t0) printf "%.2f", ((t1 - t0) * 8) / (dt * 1000000);
        else printf "0.00";
      }')"
  fi
}

# One policy snapshot for the existing tunnel total and all group counts.
# A configured entry only counts as matched if both the kernel and FSR's
# ledger contain its priority, source, destination and table. Never export IPs.
route_summary() {
  {
    ip rule show 2>/dev/null
    if [ -f "$FSR_RUN/routes.applied" ] && [ ! -L "$FSR_RUN/routes.applied" ]; then
      cat "$FSR_RUN/routes.applied"
    fi
    for group in youtube telegram iptv custom exclude_clients; do
      printf 'list %s\n' "$group"
      fsr_clean_list "$FSR_PRESETS/$group.list"
    done
  } | awk -v tab="$TABLE" '
    function host(net) { sub(/\/32$/, "", net); return net }
    $1=="list" && NF==2 { group=$2; next }
    group {
      count[group]++
      priority = (group=="telegram" ? 1510 : 1500)
      if ((priority,host($0)) in owned) matched[group]++
      next
    }
    $1=="1500:" || $1=="1510:" {
      for (i=2; i<NF; i++) if (($i=="lookup" || $i=="table") && $(i+1)==tab) {
        total++
        if (NF==7 && $2=="from" && $4=="to" && i==6)
          live[substr($1,1,4),host($3),host($5)]=1
        break
      }
      next
    }
    ($1=="1500" || $1=="1510") && $4==tab && ($1,host($2),host($3)) in live {
      owned[$1,host($3)]=1
    }
    END {
      print total+0, count["youtube"]+0, count["telegram"]+0, count["iptv"]+0, count["custom"]+0,
            count["exclude_clients"]+0, matched["youtube"]+0, matched["telegram"]+0, matched["iptv"]+0, matched["custom"]+0
    }'
}

# The dashboard and site probe use the same D2K phase numbers and freshness clock.
D2K_PHASE_JQ='
  def phase_step($p):
    # ascii_downcase does not fold the first letter of Russian phase labels.
    def has_word($a; $b): contains($a) or contains($b);
    ($p // "") |
    if has_word("подтвержден"; "Подтвержден") or has_word("подтверждён"; "Подтверждён") then 6
    elif has_word("проверяем"; "Проверяем") then 5
    elif has_word("выводим план"; "Выводим план") then 4
    elif has_word("свойств"; "Свойств") then 3
    elif has_word("распозна"; "Распозна") or has_word("продолжение потока"; "Продолжение потока") then 2
    elif has_word("форм"; "Форм") or has_word("приветств"; "Приветств") then 1
    else 0 end;'

d2k_live_age() {
  D2K_LIVE_AGE=-1
  fsr_d2k_live || return 0
  _mt="$(date -r /tmp/d2k/live.json +%s 2>/dev/null || stat -c %Y /tmp/d2k/live.json 2>/dev/null || echo 0)"
  case "$_mt" in ''|*[!0-9]*) return 0 ;; esac
  D2K_LIVE_AGE="$(( $1 - _mt ))"
  if [ "$D2K_LIVE_AGE" -lt 0 ]; then D2K_LIVE_AGE=0; fi
}

emit_status() {
  fsr_dns_effective
  IFACE="${USQUE_IFACE:-usque0}"
  TABLE="${ROUTE_TABLE:-199}"
  NOW_UP="$(awk '{print $1}' /proc/uptime 2>/dev/null || echo 0)"
  NOW_TS="$(date +%s 2>/dev/null || echo 0)"
  USQUE_UP=false
  if fsr_warp_link_up "$IFACE"; then USQUE_UP=true; fi
  read_tunnel_rates "$IFACE" "$FSR_RUN/prev.stat" "$USQUE_UP"

  CPU_CUR="$(awk '/^cpu[0-9]* / {
    total = $2+$3+$4+$5+$6+$7+$8+$9;
    idle = $5+$6;
    print $1, total, idle
  }' /proc/stat 2>/dev/null)"


  CPU_JSON='{"total":0,"cores":[]}'
  CPU_PREV="$FSR_RUN/cpu.prev"
  if [ -r "$CPU_PREV" ]; then
    CPU_JSON="$(awk '
      NR == FNR { pt[$1] = $2; pi[$1] = $3; next }
      {
        dt = $2 - pt[$1]; di = $3 - pi[$1];
        pct = (dt > 0 ? int(((dt - di) * 100) / dt + 0.5) : 0);
        if (pct < 0) pct = 0; if (pct > 100) pct = 100;
        if ($1 == "cpu") tot = pct;
        else {
          idx = substr($1, 4);
          c = c (c == "" ? "" : ",") "{\"id\":" idx ",\"pct\":" pct "}";
        }
      }
      END { printf "{\"total\":%d,\"cores\":[%s]}", tot + 0, c; }
    ' "$CPU_PREV" - <<EOF
$CPU_CUR
EOF
)"
  fi
  printf '%s\n' "$CPU_CUR" > "$CPU_PREV.tmp.$$" && mv "$CPU_PREV.tmp.$$" "$CPU_PREV"

  MEM_JSON="$(awk '
    /^MemTotal:/ { t=$2 }
    /^MemAvailable:/ { a=$2 }
    /^MemFree:/ { f=$2 }
    /^Buffers:/ { b=$2 }
    /^Cached:/ { c=$2 }
    END {
      if (a == 0) a = f + b + c;
      t_mb = int(t/1024); a_mb = int(a/1024);
      used_mb = t_mb - a_mb;
      cache_mb = int((b + c)/1024);
      proc_mb = used_mb - cache_mb; if (proc_mb < 0) proc_mb = used_mb;
      printf "{\"total_mb\":%d,\"used_mb\":%d,\"avail_mb\":%d,\"proc_mb\":%d,\"cache_mb\":%d}", t_mb, used_mb, a_mb, proc_mb, cache_mb;
    }' /proc/meminfo 2>/dev/null)"

  LOAD1="$(awk '{print $1}' /proc/loadavg 2>/dev/null || echo 0.00)"
  UP_SEC="$(awk '{print int($1)}' /proc/uptime 2>/dev/null || echo 0)"
  TEMP_C="$(fsr_read_temp_c)"
  DISK_TEMP_C="$(fsr_read_disk_temp_c)"
  CT_CUR="$(cat /proc/sys/net/netfilter/nf_conntrack_count 2>/dev/null || echo 0)"
  CT_MAX="$(cat /proc/sys/net/netfilter/nf_conntrack_max 2>/dev/null || echo 0)"
  OPT_JSON="$(df -Pk "$FSR_DISK" 2>/dev/null | awk 'NR==2 {printf "{\"used_mb\":%d,\"total_mb\":%d}", int($3/1024), int($2/1024)}')"
  [ -n "$OPT_JSON" ] || OPT_JSON='{"used_mb":0,"total_mb":0}'
  [ -n "$MEM_JSON" ] || MEM_JSON='{"total_mb":0,"used_mb":0,"avail_mb":0,"proc_mb":0,"cache_mb":0}'
  [ -n "$CPU_JSON" ] || CPU_JSON='{"total":0,"cores":[]}'
  case "${CT_CUR:-}" in ''|*[!0-9]*) CT_CUR=0 ;; esac
  case "${CT_MAX:-}" in ''|*[!0-9]*) CT_MAX=0 ;; esac
  case "${UP_SEC:-}" in ''|*[!0-9]*) UP_SEC=0 ;; esac
  case "${TEMP_C:-}" in ''|*[!0-9-]*) TEMP_C=0 ;; esac
  case "${DISK_TEMP_C:-}" in ''|*[!0-9-]*) DISK_TEMP_C=0 ;; esac

  MODEL="$(fsr_detect_model)"
  ARCH="$(fsr_detect_arch)"
  EFF_PROFILE="$PROFILE"
  [ "$EFF_PROFILE" = "auto" ] && EFF_PROFILE="$(fsr_detect_profile)"
  LAN_IP="$(fsr_detect_lan_ip "$LAN_IFACE")"
  [ -n "$LAN_IP" ] || LAN_IP="192.168.1.1"

  read -r RULES_CNT CNT_YT CNT_TG CNT_IPTV CNT_CUSTOM CNT_EXCL MATCH_YT MATCH_TG MATCH_IPTV MATCH_CUSTOM <<EOF
$(route_summary)
EOF
  case "${RULES_CNT:-}" in ''|*[!0-9]*) RULES_CNT=0 ;; esac
  if [ "$FSR_PLATFORM" = openwrt ]; then
    FWD_PKTS="$(nft list chain inet fsr_masque fsr_forward 2>/dev/null | awk '
      /fsr-masque-(forward|return)/ {for (i=1; i<NF; i++) if ($i=="packets") count+=$(i+1)}
      END { printf "%.0f", count+0 }')"
  else
    FWD_PKTS="$(iptables -L FORWARD -v -n -x 2>/dev/null | awk '/usque-masque|fsr-masque/ { s += $1 } END { printf "%d", s + 0 }')"
  fi
  [ -n "$FWD_PKTS" ] || FWD_PKTS=0

  read_d2k_update
  PROCS_JSON="$(processes_json)"
  D2K_CONTROL=false
  if [ "$D2K_PRESENT" = true ]; then
    if fsr_d2k_controller >/dev/null; then D2K_CONTROL=true; fi
    D2K_MODE="$(awk -F= '/^MODE=/ {print $2; exit}' /opt/d2k/config 2>/dev/null | tr -d '\r\n' || echo 'off')"
    D2K_QUEUE="$(awk -F= '/^QUEUE_NUM=/ {print $2; exit}' /opt/d2k/config 2>/dev/null | tr -d '\r\n' || echo '2000')"
  else
    D2K_MODE=off; D2K_QUEUE=2000
  fi
  [ -n "$D2K_MODE" ] || D2K_MODE=off
  case "$D2K_QUEUE" in ''|*[!0-9]*|0?*|??????*) D2K_QUEUE=2000 ;; esac

  d2k_live_age "$NOW_TS"

  D2K_DEFAULT='{"present":false,"live":false,"controllable":false,"confirms_count":0,"probes_used":0,"linked":false,"flows":{"total":0,"moving":0,"receiving":0,"stalled":0,"idle":0,"no_data":0,"passive":0,"in_kbps":0,"top":[]},"version":"","mode":"off","queue":2000,"live_age_sec":-1,"families_count":0,"boxes_count":0,"targets_count":0,"searches":[],"families":[],"boxes":[],"measurements":{"active":0,"limit":0,"queued":0,"free_pct":0},"update":null}'
  WARP_RECS='[]'
  D2K_JSON=""
  if fsr_d2k_live; then
    # Apply the same exclusions to the dashboard's long searches and
    # the existing recommendations. No private list leaves the router.
    IGN_FILE=/dev/null; CUSTOM_FILE=/dev/null
    if [ -f "$FSR_ETC/ignored_recs.list" ] && [ -r "$FSR_ETC/ignored_recs.list" ]; then IGN_FILE="$FSR_ETC/ignored_recs.list"; fi
    if [ -f "$FSR_PRESETS/custom.list" ] && [ -r "$FSR_PRESETS/custom.list" ]; then CUSTOM_FILE="$FSR_PRESETS/custom.list"; fi
    D2K_JSON="$(jq -cse --rawfile ignored "$IGN_FILE" --rawfile custom "$CUSTOM_FILE" --argjson ctrl "$D2K_CONTROL" --arg ver "$D2K_VER" --arg mode "$D2K_MODE" \
      --argjson qnum "$D2K_QUEUE" --argjson age "$D2K_LIVE_AGE" --argjson upd "$D2K_UPDATE" "$D2K_PHASE_JQ"'
      def proto_label($shape; $tr):
        if $shape == 6 then "TLS 1.3 + ECH"
        elif $shape == 3 then "QUIC"
        elif $shape == 1 then "TLS 1.3"
        elif $shape == 2 then "TLS 1.2"
        elif $shape == 5 then "Голос"
        elif $tr == 17 then "UDP"
        elif $tr == 6 then "TCP"
        else "—" end;
      def protocol:
        (.proto // .protocol) as $p |
        if ($p|type)=="string" and ($p|length)>0 then $p[:32]
        else proto_label(.shape; .transport) end;
      def ip_family: if .family==6 or .family=="IPv6" then "IPv6" else "IPv4" end;
      def number: (try tonumber catch 0) | if . > 0 and isfinite then . else 0 end;
      # Count matching targets across the whole snapshot. States can overlap.
      def count_where(condition): reduce (.[] | select(condition)) as $row (0; . + 1);
      def quiet: .moving == 0 and .stalled == 0;
      def flow_summary:
        [.flow_health[]? | objects | {
          target: ((.target // "") | tostring | .[:255]), proto: protocol, family: ip_family,
          flows: (.flows|number), moving: (.moving|number), stalled: (.stalled|number),
          idle: (.idle|number), no_data: (.no_data|number), passive: (.passive|number),
          in_kbps: (.in_kBps|number), bytes_in: (.bytes_in|number)
        }] | {
          total: length,
          moving: count_where(.moving > 0),
          receiving: count_where(quiet and (.in_kbps > 0 or .bytes_in > 0)),
          stalled: count_where(.stalled > 0),
          idle: count_where(quiet and .idle > 0),
          no_data: count_where(.no_data > 0),
          passive: count_where(.passive > 0),
          in_kbps: (((map(.in_kbps) | add // 0) * 10 | round) / 10),
          top: (sort_by(-.in_kbps, -.bytes_in, .target) | .[:15] | map(del(.no_data, .passive)))
        };

      # Emit two compact JSON lines from a single read of live.json. Domain
      # tokens must match exactly (e.g. api.example.org vs example.org).
      (reduce (($ignored, $custom) | split("\n")[] | split("\t")[] | split("#")[] |
        split(" ")[] | split("(")[] | split(")")[] | select(contains(".")) | ascii_downcase)
        as $host ({}; .[$host] = true)) as $excluded |
      select(length==1) | .[0] | select(type=="object") |
      (try ((
        [(.searches // [])[]
          | select((.attempts // 0) >= 5 and phase_step(.phase) != 6) | {
          target: (.target // ""),
          reason: ("D2K не подобрал (" + ((.attempts // 0)|tostring) + " попыток)"),
          attempts: (.attempts // 0)
        }]
        +
        [(.groups // [])[] | select((.active // false) == false and ((.plan_id // "") == "") and ((.evidence // []) | length) > 0) | {
          target: ((.suffix // "") | ltrimstr("*.")),
          reason: ("Нет рабочего плана D2K (" + (((.evidence // []) | length)|tostring) + " обращ.)"),
          attempts: ((.evidence // []) | length)
        }]
      )
      | map(select((.target | type) == "string" and (.target | length) > 3) | .target |= ascii_downcase)
      | map(select($excluded[.target] != true))
      | unique_by(.target)
      | .[0:12]) catch []),
      {
        present: true, live: true, controllable: $ctrl,
        flows: flow_summary,
        confirms_count: ((.confirms // []) | if type=="array" then length else (tonumber? // 0) end),
        probes_used: (.probes_used // 0),
        linked: (.linked // false),
        version: $ver,
        mode: $mode,
        queue: $qnum,
        live_age_sec: $age,
        families_count: ((.groups // []) | length),
        boxes_count: ((.boxes // []) | length),
        targets_count: ([(.boxes // [])[] | (.bindings // [])[]] | length),
        measurements: {
          active: (.measurements.active // 0),
          limit: (.measurements.limit // 0),
          queued: (.measurements.queued // 0),
          free_pct: (.measurements.free_pct // 0),
          conntrack_pct: (.measurements.conntrack_pct // 0)
        },
        searches: ([(.searches // [])[0:10][] | {
          target: (.target // "unknown"),
          family: ip_family,
          proto: protocol,
          phase: (.phase // "в очереди"),
          step: phase_step(.phase),
          since: (.since // ""),
          warp_excluded: ($excluded[(.target // "" | tostring | ascii_downcase)] == true),
          attempts: (.attempts // 0),
          probes: (.probes // 0)
        }]),
        families: ([(.groups // [])[] | {
          suffix: (.suffix // ""),
          active: (.active // false),
          plan_id: (.plan_id // ""),
          proto: protocol,
          family: ip_family,
          targets_count: ((.evidence // []) | length),
          exceptions_count: ((.exceptions // []) | length),
          targets: ([(.evidence // [])[] | (if type == "object" then (.target // .host // .domain // .sni // "") else tostring end)] | map(select(length > 0)) | unique | .[0:40])
        }] | sort_by(-.targets_count)),
        boxes: ([(.boxes // [])[] | {
          id: (.id // ""),
          kind: (if ((.signals // []) | length) > 0 then ((.signals[0].human // .signals[0].kind) // "ТСПУ") else "ТСПУ" end),
          targets: ((.bindings // []) | length),
          plans_count: ((.plans // []) | length),
          top_plan: (if ((.plans // []) | length) > 0 then (.plans[0].id // "—") else "—" end),
          successes: ([(.plans // [])[] | (.successes // 0)] | add // 0),
          active: (.active == true or any(.bindings[]?; .active == true or .enabled == true)),
          proto: protocol,
          bindings: [.bindings[:80][]? | objects | {target: ((.target // "") | tostring | .[:255]), proto: protocol}],
          domains: ([(.bindings // [])[0:4][] | (.target // "")] | join(", "))
        }] | sort_by(-.targets)),
        update: $upd
      }
    ' /tmp/d2k/live.json 2>/dev/null)" || D2K_JSON=""
    if [ -n "$D2K_JSON" ]; then
      _nl='
'
      WARP_RECS="${D2K_JSON%%"$_nl"*}"
      D2K_JSON="${D2K_JSON#*"$_nl"}"
    fi
  fi
  if [ -z "$D2K_JSON" ] && [ "$D2K_PRESENT" = true ]; then
    D2K_JSON="$(printf '%s' "$D2K_DEFAULT" | jq -c --arg ver "$D2K_VER" --argjson upd "$D2K_UPDATE" \
      --arg mode "$D2K_MODE" --argjson queue "$D2K_QUEUE" --argjson ctrl "$D2K_CONTROL" \
      '.present=true | .controllable=$ctrl | .version=$ver | .mode=$mode | .queue=$queue | .update=$upd' 2>/dev/null)" || D2K_JSON=""
  fi
  [ -n "$D2K_JSON" ] || D2K_JSON="$D2K_DEFAULT"

  fsr_warp_location "$IFACE" "$USQUE_UP"
  if [ "$RX_NOW" != 0 ] && [ "$USQUE_UP" = true ] && [ -z "$USQUE_COLO" ] && [ "$FSR_PLATFORM" != openwrt ] && ! fsr_warp_cli_running && ! fsr_awg_running && [ -r /tmp/usque.log ]; then
    c="$(tail -n 60 /tmp/usque.log 2>/dev/null | awk '/colo=/ { for (i=1;i<=NF;i++) if ($i ~ /^colo=/) { v=$i; break } } END { print v }' | cut -d= -f2 | tr -d '",;')"
    case "$c" in [A-Z][A-Z][A-Z]) USQUE_COLO="$c" ;; esac
  fi
  USQUE_MANAGED=false
  USQUE_EP=""
  USQUE_ACTIVE_SNI=""
  WARP_PORT=""
  WARP_MODE=""
  EXIT_ACTIVE=false
  if fsr_usque_managed; then
    USQUE_MANAGED=true
    if fsr_awg_running; then
      # Neither a requested AWG mode nor an old MASQUE link is evidence.
      if [ "$USQUE_UP" = true ] && [ -n "$USQUE_LOC" ] && [ -n "$USQUE_COLO" ]; then WARP_MODE=awg; fi
      WARP_PORT=null
    else
      if fsr_warp_cli_running; then
        USQUE_TRANSPORT=h3 fsr_warp_effective
        if [ "$USQUE_UP" = true ] && [ -n "$USQUE_LOC" ] && [ -n "$USQUE_COLO" ]; then EXIT_ACTIVE=true; fi
      else
        fsr_warp_effective
        WARP_MODE="$(fsr_warp_active_transport)" || WARP_MODE=""
      fi
      USQUE_EP="$WARP_IP"
      USQUE_ACTIVE_SNI="$(fsr_warp_active_sni)" || USQUE_ACTIVE_SNI=""
    fi
  fi
  if [ "$USQUE_TRANSPORT" != awg ] && [ -z "$USQUE_EP" ] && [ -f "$FSR_USQUE_DIR/config.json" ]; then
    USQUE_EP="$(jq -r --arg mode "$WARP_MODE" '
      if $mode=="h2" then (.endpoint_h2_v4 // "162.159.198.2")
      else (.endpoint_v4 // .endpoint // "") end' "$FSR_USQUE_DIR/config.json" 2>/dev/null || echo '')"
  fi
  WARP_FAIL_OPEN=false; WARP_CLI=false; WARP_DONOR=false
  [ ! -f "$FSR_RUN/usque-failopen" ] || WARP_FAIL_OPEN=true
  if fsr_warp_cli_installed; then WARP_CLI=true; fi
  EXIT_WG=false; EXIT_SOCKS=false
  if fsr_exit_saved "$FSR_ETC/warp-donor.wg"; then EXIT_WG=true; fi
  if fsr_exit_saved "$FSR_ETC/warp-donor.env"; then EXIT_SOCKS=true; fi
  EXIT_FAILURE="$(fsr_exit_failure)" || EXIT_FAILURE=""
  [ -z "$WARP_DONOR_SOCKS" ] || WARP_DONOR=true
  OPERA_JSON="$(fsr_opera_status)"
  ACTIVE_TUNNEL=none
  SELECTED="$(fsr_route_iface)"
  # Require the live FSR default, a matching policy and the verified HEV
  # pair. A stale marker, local HTTP proxy or foreign opera0 cannot qualify.
  if [ "$RULES_CNT" -gt 0 ] && fsr_route_active "$SELECTED"; then
    if [ "$SELECTED" = opera0 ]; then
      if printf '%s' "$OPERA_JSON" | jq -e '.tun_up==true' >/dev/null 2>&1; then
        ACTIVE_TUNNEL=opera0
        OPERA_JSON="$(
          read_tunnel_rates opera0 "$FSR_RUN/prev.opera.stat" true
          printf '%s' "$OPERA_JSON" | jq -c --argjson rules "$RULES_CNT" \
            --argjson rx "$RX_NOW" --argjson tx "$TX_NOW" --arg dl "$DL_MBPS" --arg ul "$UL_MBPS" \
            '. + {rules_count:$rules, rx_bytes:$rx, tx_bytes:$tx, dl_mbps:($dl|tonumber), ul_mbps:($ul|tonumber)}'
        )"
      fi
    elif [ "$WARP_FAIL_OPEN" = false ]; then
      ACTIVE_TUNNEL=usque0
    fi
  fi
  if [ "$ACTIVE_TUNNEL" != usque0 ]; then RULES_CNT=0; FWD_PKTS=0; fi
  WARP_HEALTH="$(fsr_warp_health "$USQUE_UP" "$USQUE_MANAGED" "$RULES_CNT" "$RX_NOW" "$USQUE_COLO$USQUE_LOC" "$NOW_TS")"

  if [ "$ACTIVE_TUNNEL" = none ]; then
    MATCH_YT=0; MATCH_TG=0; MATCH_IPTV=0; MATCH_CUSTOM=0
  fi

  # Per-source logs (skipped when ?lite=1 to save CPU/IO on 128/256 MB routers!)
  LITE_MODE="$(query_param lite)"
  if [ "$LITE_MODE" = "1" ]; then
    LOGS_FSR='[]'
    LOGS_USQUE='[]'
    LOGS_D2K='[]'
    LOGS_JSON='[]'
  else
    LOG_LIMIT=35
    [ "$FSR_LOG_VERBOSE" = "1" ] && LOG_LIMIT=80
    LOGS_FSR="$( ([ -r /tmp/fsr.log ] && tail -n "$LOG_LIMIT" /tmp/fsr.log) 2>/dev/null | sanitize_text | jq -R . | jq -cs . 2>/dev/null || echo '[]')"
    LOGS_USQUE="$( ([ -r /tmp/usque.log ] && tail -n 25 /tmp/usque.log | awk '{print "[usque] " $0}') 2>/dev/null | sanitize_text | jq -R . | jq -cs . 2>/dev/null || echo '[]')"
    LOGS_D2K='[]'
    if [ "$D2K_PRESENT" = true ]; then
      LOGS_D2K="$( { [ -r /opt/d2k/log/d2kd.log ] && tail -n 20 /opt/d2k/log/d2kd.log | awk '{print "[d2kd] " $0}'; [ -r /opt/d2k/log/service.log ] && tail -n 10 /opt/d2k/log/service.log | awk '{print "[d2k] " $0}'; } 2>/dev/null | tail -n 25 | sanitize_text | jq -R . | jq -cs . 2>/dev/null || echo '[]')"
    fi
    LOGS_JSON="$(jq -cn --argjson a "$LOGS_FSR" --argjson b "$LOGS_USQUE" --argjson c "$LOGS_D2K" '$a + $b + $c' 2>/dev/null || echo '[]')"
  fi

  CSRF_JSON="$(fsr_ensure_csrf_token | jq -Rs .)"
  ARMED_ROLLBACK=false
  [ -f "$FSR_RUN/arm.state" ] && ARMED_ROLLBACK=true
  FSR_UPDATE_JSON=null
  if [ -r "$FSR_RUN/updater.status" ]; then
    FSR_UPDATE_JSON="$(jq -cse 'select(length==1) | .[0] | select(type=="object")
      | {state, version, ts, error}' "$FSR_RUN/updater.status" 2>/dev/null)" || FSR_UPDATE_JSON=null
  fi

  # Cached last selfcheck summary
  LAST_SC="null"
  if [ -r /tmp/fsr-last-selfcheck.json ] && jq -e . /tmp/fsr-last-selfcheck.json >/dev/null 2>&1; then
    LAST_SC="$(jq -c . /tmp/fsr-last-selfcheck.json 2>/dev/null || echo null)"
  fi

  # SmartDNS installed check
  SDNS_INSTALLED=false
  if command -v smartdns >/dev/null 2>&1; then
    SDNS_INSTALLED=true
  fi

  MODEL_JSON="$(printf '%s' "$MODEL" | jq -Rs . 2>/dev/null || echo '""')"
  [ -n "$MODEL_JSON" ] || MODEL_JSON='""'
  EP_JSON="$(printf '%s' "$USQUE_EP" | jq -Rs . 2>/dev/null || echo '""')"
  [ -n "$EP_JSON" ] || EP_JSON='""'


  EXT_DNS_JSON="$(printf '%s' "$EXTERNAL_DNS_IP" | jq -Rs . 2>/dev/null || echo '""')"
  [ -n "$EXT_DNS_JSON" ] || EXT_DNS_JSON='""'
  SDNS_PROV_JSON="$(printf '%s' "$SMARTDNS_AI_PROVIDER" | jq -Rs . 2>/dev/null || echo '"comss"')"
  [ -n "$SDNS_PROV_JSON" ] || SDNS_PROV_JSON='"comss"'
  [ -n "$CSRF_JSON" ] || CSRF_JSON='""'

  DNS_ACTIVE_MODE="$SMARTDNS_MODE"
  if [ -n "$EXTERNAL_DNS_IP" ] && [ "$SMARTDNS_MODE" != "local" ] && [ "$SMARTDNS_MODE" != "system" ]; then
    DNS_ACTIVE_MODE="external"
  fi

  USQUE_OWNED=false; fsr_usque_owned && USQUE_OWNED=true
  USQUE_HAS_CONFIG=false; [ -s "$FSR_USQUE_DIR/config.json" ] && USQUE_HAS_CONFIG=true
  cat <<EOF
{
  "ok": true,
  "version": "$FSR_VERSION",
  "fsr_update": $FSR_UPDATE_JSON,
  "csrf_token": $CSRF_JSON,
  "rollback_armed": $ARMED_ROLLBACK,
  "ts": $NOW_TS,
  "active_tunnel": "$ACTIVE_TUNNEL",
  "opera": $OPERA_JSON,
  "system": {
    "platform": "$FSR_PLATFORM",
    "package_manager": "$FSR_PKG_MGR",
    "model": $MODEL_JSON,
    "arch": "$ARCH",
    "lan_ip": "$LAN_IP",
    "port": $FSR_PORT,
    "profile": "$EFF_PROFILE",
    "uptime_sec": $UP_SEC,
    "load1": "$LOAD1",
    "temp_c": $TEMP_C,
    "disk_temp_c": $DISK_TEMP_C,
    "conntrack_cur": $CT_CUR,
    "conntrack_max": $CT_MAX,
    "disk_opt": $OPT_JSON,
    "cpu": $CPU_JSON,
    "mem": $MEM_JSON
  },
  "usque_sni": "$USQUE_SNI",
  "config": {
    "mod_telegram": $MOD_TELEGRAM,
    "mod_youtube_iptv": $MOD_YOUTUBE_IPTV,
    "mod_d2k": $MOD_D2K,
    "mod_smartdns": $MOD_SMARTDNS,
    "tg_backend": "$TG_BACKEND",
    "smartdns_mode": "$DNS_ACTIVE_MODE",
    "external_dns_ip": $EXT_DNS_JSON,
    "smartdns_installed": $SDNS_INSTALLED,
    "smartdns_ai_enabled": ${SMARTDNS_AI_ENABLED:-1},
    "smartdns_ai_provider": $SDNS_PROV_JSON,
    "smartdns_doh_enabled": ${SMARTDNS_DOH_ENABLED:-0},
    "smartdns_gaming_enabled": ${SMARTDNS_GAMING_ENABLED:-0},
    "smartdns_port": $(fsr_smartdns_port),
    "smartdns_socket": "$FSR_DNS_STATE",
    "smartdns_lan_active": ${FSR_DNS_LAN:-false},
    "log_verbose": ${FSR_LOG_VERBOSE:-0},
    "warp_auto_failover": ${WARP_AUTO_FAILOVER:-0},
    "usque_transport": "$USQUE_TRANSPORT",
    "usque_sni": "$USQUE_SNI",
    "opera_auto_fallback": $OPERA_AUTO_FALLBACK,
    "opera_via_warp": $OPERA_VIA_WARP,
    "opera_scope": "$OPERA_SCOPE",
    "gomemlimit_mb": $GOMEMLIMIT_MB,
    "route_table": $TABLE
  },
  "warp_exit": {
    "mode": "$WARP_EXIT_MODE",
    "country": "$WARP_EXIT_COUNTRY",
    "fallback": "$WARP_EXIT_FALLBACK",
    "installed": $WARP_CLI,
    "active": $EXIT_ACTIVE,
    "reason": "$EXIT_FAILURE",
    "wg_saved": $EXIT_WG,
    "socks_saved": $EXIT_SOCKS
  },
  "usque": {
    "up": $USQUE_UP,
    "managed": $USQUE_MANAGED,
    "owned": $USQUE_OWNED,
    "has_config": $USQUE_HAS_CONFIG,
    "active_sni": "$USQUE_ACTIVE_SNI",
    "health": "$WARP_HEALTH",
    "fail_open": $WARP_FAIL_OPEN,
    "transport": "$WARP_MODE",
    "port": ${WARP_PORT:-443},
    "warp_cli": $WARP_CLI,
    "donor_configured": $WARP_DONOR,
    "iface": "$IFACE",
    "colo": "$USQUE_COLO",
    "loc": "$USQUE_LOC",
    "endpoint": $EP_JSON,
    "rules_count": $RULES_CNT,
    "fwd_packets": $FWD_PKTS,
    "rx_bytes": $RX_NOW,
    "tx_bytes": $TX_NOW,
    "dl_mbps": $DL_MBPS,
    "ul_mbps": $UL_MBPS
  },
  "presets": {
    "telegram": ${CNT_TG:-null},
    "youtube": ${CNT_YT:-null},
    "iptv": ${CNT_IPTV:-null},
    "custom": ${CNT_CUSTOM:-null},
    "excluded": ${CNT_EXCL:-null}
  },
  "routed": {
    "youtube": ${MATCH_YT:-null},
    "telegram": ${MATCH_TG:-null},
    "iptv": ${MATCH_IPTV:-null},
    "custom": ${MATCH_CUSTOM:-null}
  },
  "processes": $PROCS_JSON,
  "d2k": $D2K_JSON,
  "warp_recommendations": $WARP_RECS,
  "d2k_fallbacks": $(
    if [ -r "$FSR_ETC/d2k_fallback.tsv" ]; then
      jq -Rs 'split("\n") | map(select(length > 0) | split("\t") | {ts: .[0], domain: .[1], d2k_ver: (.[2]//""), reason: (.[3]//""), boxes: (.[4]//"")})' < "$FSR_ETC/d2k_fallback.tsv" 2>/dev/null || echo '[]'
    else
      echo '[]'
    fi
  ),
  "last_selfcheck": $LAST_SC,
  "logs": $LOGS_JSON,
  "logs_by_source": {
    "fsr": $LOGS_FSR,
    "usque": $LOGS_USQUE,
    "d2k": $LOGS_D2K
  }
}
EOF
}

config_error() {
  api_error "500 Internal Server Error" config_failed "Cannot save FSR settings"
}

tunnel_error() {
  printf '{"ok":false,"error":"Cannot restart the managed WARP tunnel"}\n'
  exit 0
}

require_managed_tunnel() {
  fsr_usque_managed || api_error "409 Conflict" unmanaged "WARP is not managed by FSR"
}

restart_tunnel() {
  require_managed_tunnel
  require_checkpoint_and_arm "Перед перезапуском WARP"
  fsr_restart_usque >/dev/null 2>&1 || tunnel_error
  printf '{"ok":true,"service":"usque","armed":true,"arm_token":"%s"}\n' "$_atok"
}

apply_list_routes() {
  if fsr_warp_link_up "$(fsr_route_iface)"; then
    "$FSR_SCRIPTS/routes-sync.sh" up >/dev/null 2>&1 || {
      printf '{"ok":false,"error":"Список сохранён, но не удалось применить маршруты"}\n'
      exit 0
    }
  fi
}

# A timed-out lookup may have written only part of the answer. Keep the
# status of nslookup itself, not the final sort or head in the pipeline.
# For 127.0.0.1 use the SmartDNS port (not 53): dig -p, then nslookup
# -port=, then a raw TCP DNS query. BusyBox 1.38 nslookup on Entware
# has no -port=, so its usage error must fall through to TCP, not fail.
site_dns_ipv4() (
  _dom="$1"; _srv="$2"; _max="$3"
  if [ "$_srv" = 127.0.0.1 ] && [ "${SMARTDNS_MODE:-}" = local ] && [ "${MOD_SMARTDNS:-0}" = 1 ]; then
    _port="$(fsr_smartdns_port)"
    if command -v dig >/dev/null 2>&1; then
      _dig="$(fsr_dns_run dig -r @127.0.0.1 -p "$_port" +tries=1 +time=2 +short "$_dom." A 2>/dev/null)" || _dig=""
      printf '%s\n' "$_dig" | awk '/^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$/ {print}' | sort -u | head -n "$_max"
      [ -n "$_dig" ] && exit 0
    fi
    if command -v nslookup >/dev/null 2>&1; then set -- nslookup; else set -- busybox nslookup; fi
    _help="$(LC_ALL=C "$@" -h </dev/null 2>&1 || true)"
    case "$_help" in
      *-port*) ;;
      *) fsr_dns_tcp_query 127.0.0.1 "$_port" "$_dom" 2>/dev/null | sort -u | head -n "$_max"; exit 0 ;;
    esac
    _rc=0
    _raw="$(LC_ALL=C fsr_dns_run "$@" -type=A "-port=$_port" "$_dom." 127.0.0.1 2>&1)" || _rc=$?
    case "$_raw" in
      *[Uu]sage:*|*'invalid option'*|*'unrecognized option'*|*'illegal option'*|*'unknown option'*|*'bad option'*) ;;
      *)
        [ "$_rc" = 0 ] || exit 0
        printf '%s\n' "$_raw" | awk '
          /^Name:/ {answer=1; next}
          answer && /Address/ {
            for (i=1; i<=NF; i++) if ($i ~ /^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$/) print $i
          }
        ' | sort -u | head -n "$_max"
        exit 0 ;;
    esac
    fsr_dns_tcp_query 127.0.0.1 "$_port" "$_dom" 2>/dev/null | sort -u | head -n "$_max"
    exit 0
  fi
  reply="$(fsr_dns_run nslookup "$_dom" "$_srv" 2>/dev/null)" || exit 0
  printf '%s\n' "$reply" | awk '
    /^Name:/ {answer=1; next}
    answer && /Address/ {
      for (i=1; i<=NF; i++) if ($i ~ /^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$/) print $i
    }
  ' | sort -u | head -n "$_max"
)

# Read the active search and existing box signals in one local snapshot.
# A direct request can start a search, so read *after* curl, before other paths.
site_d2k_state() {
  D2K_ST=skip D2K_DET="Нет данных D2K" D2K_CUT16=0 D2K_SEARCH=null
  d2k_live_age "$(date +%s 2>/dev/null || echo 0)"
  [ "$D2K_LIVE_AGE" -ge 0 ] || return 0
  _state="$(jq -rse --arg d "$DOM" --argjson age "$D2K_LIVE_AGE" "$D2K_PHASE_JQ"'
    def related:
      strings | ascii_downcase | ltrimstr("*.") | rtrimstr(".") | . as $h |
      select(contains(".") and length <= 253 and
        (. == $d or endswith("." + $d) or ($d | endswith("." + $h)))) |
      select(all(split(".")[]; length > 0 and length <= 63 and
        (startswith("-") or endswith("-") | not) and
        all(explode[]; . == 45 or (. >= 48 and . <= 57) or (. >= 97 and . <= 122))));
    def searches:
      if (.active_searches | type) == "array" then .active_searches[]
      elif (.active_searches | type) == "object" then
        .active_searches | to_entries[] | select(.value != false and .value != null) |
        .key as $key | ((.value | objects) // {}) | .target = (.target // .domain // .host // $key)
      else .searches[]? end;
    def ongoing:
      if type == "string" then {target:.} else objects end |
      select(.active != false and .done != true and .completed != true) |
      ((.target // .domain // .host) | related) as $host |
      ((.phase | strings | .[:96]) // "") as $phase |
      (phase_step($phase)) as $mapped |
      ((.step | tonumber?) // null) as $step |
      select($mapped != 6 and ($step == null or ($step > 0 and $step < 6 and $step == ($step | floor)))) |
      select((["done","completed","confirmed","failed","cancelled","queued","в очереди","В очереди"] |
        index($phase | ascii_downcase)) == null) |
      {exact:($host == $d), phase:$phase, step:($step // (if $mapped > 0 then $mapped else null end))};
    select(length == 1) | .[0] | objects |
    (if $age < 60 then
       reduce (searches | ongoing) as $s (null; if . == null or $s.exact then $s else . end)
     else null end | tojson),
    ([.boxes[]? | objects | select(any(.bindings[]?; objects | .target | related)) |
      (.signals[0].human // .id)] | unique | join("; "))
  ' /tmp/d2k/live.json 2>/dev/null)" || return 0
  {
    IFS= read -r D2K_SEARCH
    IFS= read -r D2K_BOXES || D2K_BOXES=""
  } <<EOF
$_state
EOF
  if [ -n "$D2K_BOXES" ]; then
    D2K_ST=warn D2K_DET="ТСПУ замечен: $D2K_BOXES"
    case "$D2K_BOXES" in *16*) D2K_CUT16=1 ;; esac
  else
    D2K_ST=ok D2K_DET="нет проблем в коробках D2K"
  fi
}

site_reachable() {
  case "$1:$2" in ok:200|ok:206|ok:301|ok:302) return 0 ;; *) return 1 ;; esac
}

site_blocked() {
  case "$1:$2:$3" in warn:403:0|warn:451:0|fail:000:28) return 0 ;; *) return 1 ;; esac
}

# LAN policy is separate from the router's own ip route get. Count a host
# only when the live kernel policy and the FSR ledger agree for every IP.
site_warp_covered() (
  [ -n "$1" ] && [ "$MOD_YOUTUBE_IPTV" = 1 ] && [ ! -f "$FSR_RUN/usque-failopen" ] &&
    [ "$(fsr_route_iface)" = "$USQUE_IFACE" ] && fsr_route_active "$USQUE_IFACE" || exit 1
  ip rule show 2>/dev/null | awk -v addresses="$1" -v table="$ROUTE_TABLE" '
    function host(net) {sub(/\/32$/, "", net); return net}
    FILENAME=="-" {
      if (NF!=7 || $2!="from" || $4!="to" || ($6!="lookup" && $6!="table")) next
      if ($1=="1495:") geo[host($5)]=1
      if ($1=="1500:" && $7==table) live[host($3),host($5)]=1
      next
    }
    $1=="1500" && $4==table && (host($2),host($3)) in live {owned[host($3)]=1}
    END {
      n=split(addresses,ips," ")
      for (i=1;i<=n;i++) if (!(ips[i] in owned) || ips[i] in geo) exit 1
      exit !n
    }' - "$FSR_RUN/routes.applied"
)

site_has_region_warning() {
  head -c 2048 "$1" | LC_ALL=C grep -Eiq 'block access from your country|not available in your country|geoblock'
}

# Keep curl's limit and error code. A server can ignore Range and send a
# valid page larger than the local sample. No other transfer error is OK.
site_http() {
  : > "$_html_tmp" || api_error "500 Internal Server Error" probe_failed "Cannot prepare site check"
  SITE_RC=0
  _site_out="$(curl -q --proto '=http,https' --proto-redir '=http,https' "$@" \
    -sL -o "$_html_tmp" --max-filesize 524288 --max-time 6 --range 0-65535 \
    -w '%{http_code} %{time_total} %{size_download}' "$PAGE" 2>/dev/null)" || SITE_RC=$?
  IFS=' ' read -r SITE_CODE SITE_MS SITE_KB <<EOF
$(printf '%s\n' "$_site_out" | awk '{
  printf "%s %d %d\n", ($1 ~ /^[1-5][0-9][0-9]$/ ? $1 : "000"), $2*1000, $3/1024; exit
}')
EOF
  SITE_CODE=${SITE_CODE:-000}
  SITE_GEO=0
  if [ "$SITE_CODE" = 451 ] || site_has_region_warning "$_html_tmp"; then SITE_GEO=1; fi
  case "$SITE_CODE:$SITE_RC" in
    000:*) SITE_ST=fail ;;
    *:0|200:63|206:63|301:63|302:63)
      case "$SITE_CODE:$SITE_GEO" in
        [45]??:*|*:1) SITE_ST=warn ;;
        *) SITE_ST=ok ;;
      esac ;;
    *) SITE_ST=fail ;;
  esac
  SITE_DET="HTTP $SITE_CODE · $SITE_MS мс"
  case "$SITE_ST" in
    ok) SITE_DET="$SITE_DET · $SITE_KB КБ" ;;
    fail) SITE_DET="обрыв / таймаут (HTTP $SITE_CODE, rc=$SITE_RC, $SITE_MS мс)" ;;
  esac
}

# The listener must belong to FSR. A transparent tunnel uses SOCKS5, while
# older standalone builds speak HTTP. Override NO_PROXY for this request.
site_opera_proxy() {
  fsr_opera_owned && fsr_opera_listening "$_op_pid" || return 1
  case "$_op_socks" in
    0) site_http -x http://127.0.0.1:18080 --noproxy '' -4 ;;
    1) site_http -x socks5h://127.0.0.1:18080 --noproxy '' -4 ;;
    *) return 1 ;;
  esac
}

require_d2k() {
  fsr_d2k_present || api_error "409 Conflict" d2k_missing "D2K is not installed"
}

# Only fixed verbs and platform-owned init paths. The D2K boot bridge
# uses the same engine verbs as Entware, native procd services use start/stop.
run_d2k_action() {
  require_d2k
  _svc="$(fsr_d2k_controller)" || api_error "503 Service Unavailable" d2k_service_missing "D2K service is unavailable"
  [ ! -f "$FSR_RUN/arm.state" ] || api_error "409 Conflict" busy "Network change pending"
  _verb="$1"
  case "$_svc:$1" in */S99d2k:start|*/S99d2k:stop|*/S99d2k:restart) _verb="engine-$1" ;; esac
  require_checkpoint_and_arm "D2K ($1)"
  case "$1" in
    start) fsr_set_conf MOD_D2K 1 || config_error ;;
    stop) fsr_set_conf MOD_D2K 0 || config_error ;;
  esac
  if [ "$1" = update-install ]; then
    run_locked_background "$_svc" "$_verb"
  else
    "$_svc" "$_verb" </dev/null >/dev/null 2>&1 || api_error "502 Bad Gateway" d2k_failed "D2K service command failed"
  fi
  fsr_log "D2K: $_verb"
  response_headers
  printf '{"ok":true,"started":true,"service":"d2k","armed":true,"arm_token":"%s"}\n' "$_atok"
  exit 0
}

authorize_action
require_dns_port() {
  case "$(SMARTDNS_PORT="$1" fsr_smartdns_state)" in
    foreign) api_error "409 Conflict" dns_external "The DNS port belongs to another service" ;;
    free|owned) ;;
    *) api_error "503 Service Unavailable" dns_unknown "Cannot verify DNS port ownership" ;;
  esac
}

# Check presence after CSRF and the shared write lock, before emitting headers.
case "$ACTION" in
  d2k_start) run_d2k_action start ;;
  d2k_stop) run_d2k_action stop ;;
  d2k_restart) run_d2k_action restart ;;
  d2k_clear_found) run_d2k_action clear-found ;;
  d2k_update_install) run_d2k_action update-install ;;
  d2k_*|return_to_d2k) require_d2k ;;
  bulk_add)
    BODY="$(read_post_body)"
    LIST="$(printf '%s' "$BODY" | jq -r '.list // "custom"' 2>/dev/null)"
    VERIFY="$(printf '%s' "$BODY" | jq -r '.verify_warp == true' 2>/dev/null)"
    TEXT="$(printf '%s' "$BODY" | jq -r '.text // ""' 2>/dev/null)"
    if [ "$VERIFY" = true ]; then
      # Diagnostics target measured hostnames, never arbitrary CIDRs.
      [ "$LIST" = custom ] && [ "${#TEXT}" -le 1024 ] && [ -n "$TEXT" ] &&
        [ "$(printf '%s\n' "$TEXT" | fsr_geo_filter)" = "$TEXT" ] ||
        api_error "400 Bad Request" bad_input "Enter a valid domain (e.g. x.com)"
      [ "$MOD_YOUTUBE_IPTV" = 1 ] && [ ! -f "$FSR_RUN/usque-failopen" ] &&
        [ "$(fsr_route_iface)" = "$USQUE_IFACE" ] && fsr_warp_link_up "$USQUE_IFACE" ||
        api_error "409 Conflict" warp_unavailable "WARP group routing is unavailable"
    fi
    ;;
  toggle)
    BODY="$(read_post_body)"
    MOD="$(printf '%s' "$BODY" | jq -r '.module // ""' 2>/dev/null)"
    EN="$(printf '%s' "$BODY" | jq -r '.enable // 0' 2>/dev/null)"
    case "$EN" in 1|true) EN=1 ;; *) EN=0 ;; esac
    if [ "$MOD" = smartdns ] && [ "$EN" = 1 ]; then require_dns_port "$(fsr_smartdns_port)"; fi
    if [ "$MOD" = d2k ]; then
      if [ "$EN" = 1 ]; then run_d2k_action start; else run_d2k_action stop; fi
    fi ;;
  service_restart)
    BODY="$(read_post_body)"
    SVC="$(printf '%s' "$BODY" | jq -r '.service // ""' 2>/dev/null)"
    if [ "$SVC" = smartdns ]; then
      require_dns_port "$(fsr_smartdns_port)"
      [ "$SMARTDNS_MODE" = local ] && [ "$MOD_SMARTDNS" = 1 ] ||
        api_error "409 Conflict" dns_inactive "Local SmartDNS is off"
    fi
    case "$SVC" in d2k|d2kd|d2kc|d2ktg) run_d2k_action restart ;; esac ;;
  smartdns)
    BODY="$(read_post_body)"
    SMODE="$(printf '%s' "$BODY" | jq -r '.mode // ""' 2>/dev/null)"
    if [ "${SMODE:-$SMARTDNS_MODE}" = local ]; then require_dns_port "$(fsr_smartdns_port)"; fi ;;
  set_tg_backend)
    BODY="$(read_post_body)"
    BK="$(printf '%s' "$BODY" | jq -r '.backend // ""' 2>/dev/null)"
    if [ "$BK" = d2ktg ]; then require_d2k; fi ;;
esac
case "$ACTION" in
  d2k_issue_report|backup|presets|opera_status|opera_enable|opera_region|opera_scope|opera_geo_add|opera_auto_fallback|opera_install|\
  warp_countries|warp_exit_test|warp_exit_apply|warp_donor_delete|warp_cli_install|warp_register|\
  set_transport|set_warp_sni|warp_probe|warp_apply|warp_migrate_test|\
  fsr_update_install|usque_update_install|smartdns_update_install) ;;
  *) DEFER_HEADERS=0; header_json ;;
esac

case "$ACTION" in
  status)
    if [ "$(query_param confirm_probe)" = 1 ]; then
      # Do not wait for WARP or DNS while confirming panel reachability.
      _pending=false
      [ ! -f "$FSR_RUN/arm.state" ] || _pending=true
      fsr_ensure_csrf_token | jq -Rsc --argjson pending "$_pending" \
        '{ok:true,csrf_token:.,rollback_armed:$pending}'
    else
      emit_status
    fi
    ;;
  warp_countries|warp_exit_test|warp_exit_apply|warp_donor_delete)
    require_managed_tunnel
    [ "$USQUE_TRANSPORT" != awg ] || api_error "409 Conflict" masque_only "Select MASQUE first"
    [ ! -e "$FSR_RUN/arm.state" ] || api_error "409 Conflict" busy "Network change pending"
    umask 077
    _exit_dir="$(mktemp -d "$FSR_RUN/exit.XXXXXX")" || config_error
    trap 'rm -rf "$_exit_dir"; fsr_update_unlock' 0
    read_post_body > "$_exit_dir/body" || config_error
    case "$ACTION" in
      warp_countries)
        _refresh="$(jq -sr 'if length==1 and (.[0]|type)=="object" and
          (.[0].refresh|type)=="boolean" then .[0].refresh else "invalid" end' "$_exit_dir/body" 2>/dev/null)"
        case "$_refresh" in
          true) fsr_gate_refresh || api_error "502 Bad Gateway" catalog_unavailable "VPN Gate catalogue unavailable" ;;
          false) ;;
          *) api_error "400 Bad Request" bad_input "Invalid catalogue request" ;;
        esac
        _countries="$(fsr_gate_countries)" || api_error "502 Bad Gateway" catalog_unavailable "Invalid VPN Gate cache"
        response_headers
        printf '%s\n' "$_countries" | jq -c '.+{ok:true}'
        exit 0 ;;
      warp_donor_delete)
        _mode="$(jq -ser 'select(length==1) | .[0].mode | select(.=="wg" or .=="socks5")' "$_exit_dir/body" 2>/dev/null)" ||
          api_error "400 Bad Request" bad_input "Unknown donor"
        [ "$_mode" != "$WARP_EXIT_MODE" ] || api_error "409 Conflict" donor_active "Switch the live tunnel first"
        case "$_mode" in wg) _file=warp-donor.wg ;; socks5) _file=warp-donor.env ;; esac
        [ ! -L "$FSR_ETC/$_file" ] && rm -f "$FSR_ETC/$_file" || config_error
        response_headers
        echo '{"ok":true}'
        exit 0 ;;
    esac
    fsr_exit_input "$_exit_dir" || api_error "400 Bad Request" bad_exit "Invalid or missing exit settings"
    if [ "$EXIT_MODE" != auto ] || [ "$ACTION" = warp_exit_test ]; then
      fsr_warp_cli_installed || api_error "409 Conflict" missing_cli "Install warp-cli first"
    fi
    if [ "$EXIT_MODE" = vpngate ]; then
      fsr_gate_cached || fsr_gate_refresh || api_error "502 Bad Gateway" catalog_unavailable "VPN Gate catalogue unavailable"
      jq -e --arg cc "$EXIT_COUNTRY" 'any(.countries[]; .cc==$cc and (.servers|length)>0)' \
        "$FSR_RUN/vpngate-cache.json" >/dev/null 2>&1 || api_error "409 Conflict" no_servers "No servers for this country"
    fi
    if [ "$ACTION" = warp_exit_test ]; then
      . "$FSR_SCRIPTS/warp-probe.sh"
      _migrated=true
      if [ "$EXIT_MODE" = auto ]; then _migrated=false; fi
      if ! ( WARP_EXIT_MODE="$EXIT_MODE"; WARP_EXIT_COUNTRY="$EXIT_COUNTRY"
             fsr_exit_launch test "$_exit_dir" "$EXIT_ETC"
           ) > "$_exit_dir/result" 2> "$_exit_dir/error"; then
        _cause="$(awk 'NR==1 && NF==2 && $1=="warp-cli:" {print $2}' "$_exit_dir/error")"
        _cause="$(fsr_exit_reason "$_cause")" || _cause=connection_failed
        api_error "502 Bad Gateway" "$_cause" "Could not confirm the WARP exit"
      fi
      _trace="$(fsr_warp_result "$_migrated" < "$_exit_dir/result")" ||
        api_error "502 Bad Gateway" trace_failed "Invalid exit trace"
      if [ "$EXIT_MODE" = vpngate ] && [ "$(printf '%s' "$_trace" | jq -r .loc)" != "$EXIT_COUNTRY" ]; then
        api_error "502 Bad Gateway" country_mismatch "Exit country mismatch"
      fi
      response_headers
      printf '%s\n' "$_trace"
      exit 0
    fi
    if [ "$EXIT_FALLBACK" = opera ] && [ "$OPERA_AUTO_FALLBACK" != 1 ]; then
      api_error "409 Conflict" fallback_disabled "Enable Opera automatic fallback first"
    fi
    # Reject a malformed profile before writing a snapshot or stopping WARP.
    if [ "$EXIT_MODE" = wg ] || [ "$EXIT_MODE" = socks5 ]; then
      ( WARP_EXIT_MODE="$EXIT_MODE"; fsr_exit_launch check "$_exit_dir" "$EXIT_ETC" ) ||
        api_error "400 Bad Request" bad_exit "Invalid or missing exit settings"
    fi
    _previous_pid="$(fsr_warp_process_pid)" || _previous_pid=""
    _exit_start="$(awk '{print int($1)}' /proc/uptime 2>/dev/null)" || config_error
    require_checkpoint_and_arm "Перед сменой страны выхода WARP"
    fsr_exit_save "$_exit_dir" || config_error
    fsr_load_conf
    rm -f "$FSR_RUN/warp-exit-failed" "$FSR_RUN/usque-loc" "$FSR_RUN/usque-fails" "$FSR_RUN/warp-probe.json" || config_error
    if ! fsr_restart_usque >/dev/null 2>&1 || ! fsr_exit_wait "$_previous_pid" "$_exit_start" || ! fsr_exit_routes; then
      _cause="$(fsr_exit_failure)" || _cause=connection_failed
      if [ "$WARP_EXIT_MODE" != auto ]; then
        fsr_exit_recover "$_cause" || _cause=fallback_failed
      fi
      # No arm token on failure. The original checkpoint remains authoritative.
      api_error "502 Bad Gateway" "$_cause" "Exit not confirmed. Automatic rollback remains armed."
    fi
    response_headers
    printf '{"ok":true,"armed":true,"arm_token":"%s","loc":"%s","colo":"%s"}\n' \
      "$_atok" "$USQUE_LOC" "$USQUE_COLO"
    ;;
  set_warp_sni|warp_probe|warp_apply|warp_migrate_test)
    [ "$USQUE_TRANSPORT" != awg ] || api_error "409 Conflict" masque_only "Select MASQUE first"
    if [ "$ACTION" = warp_migrate_test ] &&
       { [ ! -f "$FSR_SBIN/warp-cli" ] || [ ! -x "$FSR_SBIN/warp-cli" ]; }; then
      response_headers
      echo '{"ok":true,"installed":false}'
      exit 0
    fi
    require_managed_tunnel
    [ ! -e "$FSR_RUN/arm.state" ] || api_error "409 Conflict" busy "Network change pending"
    . "$FSR_SCRIPTS/warp-probe.sh"
    case "$ACTION" in
      set_warp_sni)
        # Reject control bytes in jq before command substitution can discard
        # a NUL or trailing newline and accidentally turn a bad value into reset.
        SNI="$(read_post_body | jq -ser '
          select(length==1) | .[0] | select(type=="object") | .sni |
          select(type=="string" and length<=253 and
            (explode | all(.==45 or .==46 or (.>=48 and .<=57) or (.>=97 and .<=122))))' 2>/dev/null)" ||
          api_error "400 Bad Request" bad_sni "Enter a valid lowercase domain name"
        if [ -n "$SNI" ] && ! fsr_valid_sni "$SNI"; then
          api_error "400 Bad Request" bad_sni "Enter a valid lowercase domain name"
        fi
        require_checkpoint_and_arm "WARP SNI"
        fsr_set_conf USQUE_SNI "$SNI" &&
          rm -f "$FSR_RUN/usque-sni" "$FSR_RUN/usque-candidate" "$FSR_RUN/warp-probe.json" "$FSR_RUN/usque-fails" ||
          api_error "500 Internal Server Error" save_failed "Cannot save FSR settings"
        fsr_restart_usque >/dev/null 2>&1 ||
          api_error "502 Bad Gateway" restart_failed "Cannot restart the managed WARP tunnel"
        response_headers
        printf '{"ok":true,"armed":true,"arm_token":"%s","usque_sni":"%s"}\n' "$_atok" "$SNI" ;;
      warp_probe)
        if fsr_warp_cli_running; then USQUE_TRANSPORT=h3; fi
        fsr_probe_cache || api_error "502 Bad Gateway" probe_failed "WARP endpoint check failed"
        response_headers
        cat "$FSR_RUN/warp-probe.json" ;;
      warp_apply)
        if fsr_warp_cli_running; then USQUE_TRANSPORT=h3; fi
        _request="$(read_post_body)"
        fsr_probe_requested <<EOF || api_error "409 Conflict" stale_pick "Check WARP endpoints again before applying"
$_request
EOF
        require_checkpoint_and_arm "WARP ($PICK_IP:$PICK_PORT)"
        fsr_warp_save_pick || api_error "500 Internal Server Error" save_failed "Cannot save FSR settings"
        fsr_restart_usque >/dev/null 2>&1 ||
          api_error "502 Bad Gateway" restart_failed "Cannot restart the managed WARP tunnel"
        response_headers
        printf '{"ok":true,"armed":true,"arm_token":"%s","endpoint":"%s","port":%s,"transport":"%s"}\n' \
          "$_atok" "$PICK_IP" "$PICK_PORT" "$PICK_MODE" ;;
      warp_migrate_test)
        _donor="$(read_post_body | jq -ser '
          select(length==1) | .[0] | select(type=="object") |
          if has("donor") then .donor | select(type=="string" and length<=21 and
            (explode | all(.==46 or .==58 or (.>=48 and .<=57))))
          else "default" end' 2>/dev/null)" ||
          api_error "400 Bad Request" bad_donor "Enter an IPv4 address and port for UDP SOCKS5"
        if [ "$_donor" = default ]; then _donor="$WARP_DONOR_SOCKS"; fi
        [ -z "$_donor" ] || fsr_valid_donor "$_donor" ||
          api_error "400 Bad Request" bad_donor "Enter an IPv4 address and port for UDP SOCKS5"
        _trace="$(fsr_warp_test "$_donor")" ||
          api_error "502 Bad Gateway" migration_failed "WARP exit or migration could not be verified"
        response_headers
        printf '%s\n' "$_trace" ;;
    esac
    ;;
  opera_status)
    [ "${REQUEST_METHOD:-GET}" = GET ] || api_error "405 Method Not Allowed" method "GET required"
    response_headers
    printf '{"ok":true,"opera":%s}\n' "$(fsr_opera_status)"
    ;;
  opera_enable|opera_region|opera_scope|opera_auto_fallback|opera_geo_add)
    _names=""
    if [ "$ACTION" = opera_geo_add ]; then
      # Bound the batch to one catalog entry. Check raw code points before
      # converting to a line protocol (no jq regular expressions on Entware).
      _names="$(read_post_body | jq -ser '
        select(length==1) | .[0].domains
        | select(type=="array" and length>=1 and length<=4)
        | select(all(.[]; type=="string" and length>0 and length<=253 and
            all(explode[]; (.>=97 and .<=122) or (.>=48 and .<=57) or .==45 or .==46)))
        | unique | .[]' 2>/dev/null)" || api_error "400 Bad Request" bad_input "Invalid geo domains"
      while IFS= read -r _name; do
        fsr_valid_sni "$_name" || api_error "400 Bad Request" bad_input "Invalid geo domains"
      done <<EOF
$_names
EOF
      fsr_opera_warp_src >/dev/null || api_error "409 Conflict" warp_required "A working WARP link is required"
      _want=1; _region=EU; _scope=geo; _auto="$OPERA_AUTO_FALLBACK"
    else
    # Slurp to reject empty input and multiple JSON documents. Only emit
    # allowlisted values so shell parsing never normalises arbitrary user input.
    _change="$(read_post_body | jq -ser --arg action "$ACTION" \
        --arg region "$OPERA_REGION" --arg enabled "$OPERA_ENABLED" --arg auto "$OPERA_AUTO_FALLBACK" --arg scope "$OPERA_SCOPE" '
      if length != 1 or (.[0] | type) != "object" then empty else .[0] end
      | (if $action == "opera_region" or $action=="opera_scope" then $enabled
         elif .enable == true or .enable == 1 then "1"
         elif .enable == false or .enable == 0 then "0"
         else empty end) as $inputFlag
      | (if $action=="opera_region" or has("region") then .region else $region end) as $r
      | select($r=="EU" or $r=="AM" or $r=="AS")
      | (if $action=="opera_scope" or has("scope") then .scope else $scope end) as $s
      | select($s=="geo" or $s=="all")
      | (if $action=="opera_auto_fallback" then $enabled+" "+$r+" "+$inputFlag
         else $inputFlag+" "+$r+" "+$auto end)+" "+$s
    ' 2>/dev/null)" || api_error "400 Bad Request" bad_input "Invalid Opera Proxy settings"
    read -r _want _region _auto _scope <<EOF
$_change
EOF
    fi
    if [ "$ACTION" = opera_auto_fallback ] && [ "$_auto" = 1 ]; then
      # Monitoring an adopted WARP link grants no control over its process.
      [ "$WARP_WATCHDOG" = 1 ] || api_error "409 Conflict" watchdog_disabled "Enable the WARP watchdog first"
    fi
    if { [ "$_want" = 1 ] || [ "$_auto" = 1 ]; } && ! fsr_opera_binary; then
      api_error "503 Service Unavailable" missing "Opera Proxy binary not installed"
    fi
    # Never replace another pending rollback token on a failed proxy operation.
    if [ -f "$FSR_RUN/arm.state" ]; then
      api_error "409 Conflict" busy "Network change pending"
    fi
    require_checkpoint_and_arm "Opera Proxy ($_region)"
    _rc=0
    if [ "$ACTION" = opera_geo_add ]; then
      "$FSR_SCRIPTS/opera-proxy.sh" geo-add "$_names" >/dev/null 2>&1 || _rc=$?
    else
      "$FSR_SCRIPTS/opera-proxy.sh" configure "$_want" "$_region" "$_auto" "$_scope" >/dev/null 2>&1 || _rc=$?
    fi
    if [ "$_rc" != 0 ]; then
      # For these failures the manager has already preserved the old state.
      case "$_rc" in
        2|3|4|5|7|8|9|10|11|12|13) "$FSR_SCRIPTS/rollback-arm.sh" confirm "$_atok" >/dev/null 2>&1 || true ;;
      esac
      case "$_rc" in
        2) api_error "400 Bad Request" bad_input "Invalid Opera Proxy settings" ;;
        3) api_error "503 Service Unavailable" missing "Opera Proxy binary not installed" ;;
        4) api_error "409 Conflict" port_busy "Opera Proxy port is busy" ;;
        5) api_error "502 Bad Gateway" start_failed "Opera Proxy did not start" ;;
        6) api_error "500 Internal Server Error" stop_failed "Opera Proxy could not stop or recover" ;;
        7) api_error "500 Internal Server Error" save_failed "Cannot save Opera Proxy settings" ;;
        8) api_error "409 Conflict" busy "Network change pending" ;;
        9) api_error "422 Unprocessable Entity" geo_unresolved "Could not route all requested domains" ;;
        10) api_error "409 Conflict" warp_required "A working WARP link is required" ;;
        11) api_error "503 Service Unavailable" tun_required "Opera requires a working transparent tunnel" ;;
        12) api_error "502 Bad Gateway" region_preserved "Opera region unavailable, previous tunnel retained" ;;
        13) api_error "409 Conflict" region_probe_busy "Opera region check port is busy" ;;
        *) api_error "500 Internal Server Error" manager_failed "Opera Proxy manager failed" ;;
      esac
    fi
    fsr_load_conf
    response_headers
    printf '{"ok":true,"armed":true,"arm_token":"%s","opera":%s}\n' "$_atok" "$(fsr_opera_status)"
    ;;
  confirm_net)
    _atok="$(printf '%s' "$CONFIRM_BODY" | jq -ser '
      select(length==1) | .[0].token | select(type=="string" and length>0 and length<=180 and
        (explode|all((.>=48 and .<=57) or (.>=65 and .<=90) or (.>=97 and .<=122) or .==45 or .==95)))
    ' 2>/dev/null)" || _atok=""
    if [ -n "$_atok" ] && "$FSR_SCRIPTS/rollback-arm.sh" confirm "$_atok" >/dev/null 2>&1; then
      printf '{"ok":true,"confirmed":true}\n'
    else
      printf '{"ok":false,"confirmed":false,"error":"Token mismatch or expired"}\n'
    fi
    ;;
  diag_export)
    BODY="$(read_post_body)"
    _sc="$(printf '%s' "$BODY" | jq -r '.scope // "fsr"' 2>/dev/null)"
    case "$_sc" in fsr|full) ;; *) _sc="fsr" ;; esac
    _tsf="$(date '+%Y%m%d-%H%M' 2>/dev/null || echo 'diag')"
    _fn="fsr-diag-${_tsf}.txt"
    [ "$_sc" = "fsr" ] && _fn="fsr-only-diag-${_tsf}.txt"
    _txt="$(build_diag_text "$_sc")"
    jq -cn --arg fn "$_fn" --arg txt "$_txt" '{ok:true, filename:$fn, content:$txt}'
    ;;
  toggle)
    case "$MOD" in
      telegram)
        require_checkpoint_and_arm "Перед переключением Telegram ($EN)"
        fsr_set_conf MOD_TELEGRAM "$EN" || config_error
        fsr_load_conf
        if fsr_warp_link_up "$(fsr_route_iface)"; then
          if ! "$FSR_SCRIPTS/routes-sync.sh" up >/dev/null 2>&1; then
            printf '{"ok":false,"error":"Не удалось применить маршруты Telegram"}\n'
            exit 0
          fi
        fi
        fsr_log "toggle telegram -> $EN (backend=$TG_BACKEND)"
        printf '{"ok":true,"module":"%s","enable":%s,"armed":true,"arm_token":"%s"}\n' "$MOD" "$EN" "$_atok"
        exit 0
        ;;
      youtube_iptv)
        require_checkpoint_and_arm "Перед переключением WARP туннеля ($EN)"
        fsr_set_conf MOD_YOUTUBE_IPTV "$EN" || config_error
        fsr_load_conf
        if fsr_warp_link_up "$(fsr_route_iface)"; then
          if ! "$FSR_SCRIPTS/routes-sync.sh" up >/dev/null 2>&1; then
            printf '{"ok":false,"error":"Не удалось применить маршруты WARP"}\n'
            exit 0
          fi
        fi
        fsr_log "toggle youtube_iptv -> $EN"
        printf '{"ok":true,"module":"%s","enable":%s,"armed":true,"arm_token":"%s"}\n' "$MOD" "$EN" "$_atok"
        exit 0
        ;;
      smartdns)
        require_checkpoint_and_arm "Перед переключением локального SmartDNS"
        # Enabling the toggle must start local SmartDNS, not leave it in
        # standby/system. The pre-check above already rejected a foreign
        # listener on the SmartDNS port (5354 by default).
        if [ "$EN" = 1 ]; then
          case "$SMARTDNS_MODE" in
            standby|system) fsr_set_conf SMARTDNS_MODE local || config_error ;;
          esac
        fi
        fsr_set_conf MOD_SMARTDNS "$EN" || config_error
        fsr_load_conf
        if ! "$FSR_SCRIPTS/smartdns-sync.sh" apply >/dev/null 2>&1; then
          printf '{"ok":false,"error":"Не удалось применить состояние локального SmartDNS"}\n'
          exit 0
        fi
        fsr_log "toggle smartdns -> $EN (mode=$SMARTDNS_MODE)"
        printf '{"ok":true,"module":"%s","enable":%s,"armed":true,"arm_token":"%s"}\n' "$MOD" "$EN" "$_atok"
        exit 0
        ;;
      *)
        printf '{"ok":false,"error":"Unknown module"}\n'
        exit 0
        ;;
    esac
    printf '{"ok":true,"module":"%s","enable":%s}\n' "$MOD" "$EN"
    ;;
  selfcheck)
    "$FSR_SCRIPTS/selfcheck.sh" --json
    ;;
  backup)
    if ! bdir="$(fsr_checkpoint 2>/dev/null)"; then
      api_error "500 Internal Server Error" backup_failed "Could not create a restore point. Check free disk space. Change canceled."
    fi
    response_headers
    printf '{"ok":true,"path":%s}\n' "$(printf '%s' "$bdir" | jq -Rs .)"
    ;;
  backups)
    _tmp_b="$FSR_RUN/bkp-list.$$.tsv"
    : > "$_tmp_b"
    for _d in $(ls -1dt "$FSR_BACKUP"/* 2>/dev/null); do
      [ -d "$_d" ] || continue
      [ -L "$_d" ] && continue
      _id="$(basename "$_d")"
      _ts=""
      _rsn=""
      if [ -r "$_d/meta.txt" ]; then
        _ts="$(awk -F= '/^TS=/ {print substr($0,4); exit}' "$_d/meta.txt")"
        _rsn="$(awk -F= '/^REASON=/ {print substr($0,8); exit}' "$_d/meta.txt")"
      fi
      [ -n "$_ts" ] || _ts="$(date -r "$_d" '+%Y-%m-%d %H:%M:%S' 2>/dev/null || echo '')"
      if [ -z "$_rsn" ]; then
        case "$_id" in
          initial) _rsn="Исходное состояние до установки FSR" ;;
          auto-*) _rsn="Авто-точка перед изменением" ;;
          *) _rsn="Ручной бэкап" ;;
        esac
      fi
      printf '%s\t%s\t%s\n' "$_id" "$_ts" "$_rsn" >> "$_tmp_b"
    done
    jq -Rs 'split("\n") | map(select(length > 0) | split("\t") | {id: .[0], ts: .[1], reason: .[2], is_initial: (.[0] == "initial")}) | {ok: true, backups: .}' < "$_tmp_b"
    rm -f "$_tmp_b"
    ;;
  rollback)
    BODY="$(read_post_body)"
    BID="$(printf '%s' "$BODY" | jq -r '.id // ""' 2>/dev/null | tr -cd 'A-Za-z0-9._-')"
    if out="$("$FSR_SCRIPTS/rollback.sh" "$BID" 2>&1)"; then
      printf '{"ok":true,"message":%s}\n' "$(printf '%s' "$out" | jq -Rs .)"
    else
      printf '{"ok":false,"error":%s}\n' "$(printf '%s' "${out:-Откат завершился с ошибкой}" | jq -Rs .)"
    fi
    ;;
  lan_devices)
    EXCL_SET="$(fsr_clean_list "$FSR_PRESETS/exclude_clients.list" | jq -R . | jq -cs . 2>/dev/null || echo '[]')"
    fsr_list_lan_devices_tsv | jq -Rs --argjson excl "$EXCL_SET" '
      split("\n")
      | map(select(length > 0) | split("\t") | (.[0]) as $ip | {
          ip: $ip,
          name: (.[1] // $ip),
          mac: (.[2] // ""),
          active: (.[3] == "1"),
          excluded: (($excl | index($ip)) != null)
        })
      | sort_by((if .excluded then 0 else 1 end), (if .active then 0 else 1 end), .name)
      | {ok: true, devices: .}
    '
    ;;
  set_tg_backend)
    case "$BK" in
      usque|d2ktg)
        require_checkpoint_and_arm "Перед сменой маршрута Telegram ($BK)"
        fsr_set_conf TG_BACKEND "$BK" || config_error
        fsr_load_conf
        if fsr_warp_link_up "$(fsr_route_iface)"; then
          if ! "$FSR_SCRIPTS/routes-sync.sh" up >/dev/null 2>&1; then
            printf '{"ok":false,"error":"Не удалось перестроить маршруты Telegram"}\n'
            exit 0
          fi
        fi
        fsr_log "Telegram backend -> $BK"
        printf '{"ok":true,"backend":"%s","armed":true,"arm_token":"%s"}\n' "$BK" "$_atok"
        ;;
      *)
        printf '{"ok":false,"error":"Допустимо: usque или d2ktg"}\n'
        ;;
    esac
    ;;
  bulk_add)
    set -f
    GRP="$(printf '%s' "$BODY" | jq -r '.group // ""' 2>/dev/null | tr -d '\r\n#')"
    VERIFY_IPS=""
    case "$LIST" in
      custom|exclude_clients) ;;
      *) set +f; printf '{"ok":false,"error":"Недопустимый список"}\n'; exit 0 ;;
    esac
    TARGET_FILE="$FSR_PRESETS/$LIST.list"
    require_checkpoint_and_arm "Перед добавлением в $LIST.list"
    mkdir -p "$FSR_PRESETS" && [ ! -L "$TARGET_FILE" ] &&
      { [ ! -e "$TARGET_FILE" ] || [ -f "$TARGET_FILE" ]; } && touch "$TARGET_FILE" || config_error
    DNS_SRV="127.0.0.1"
    [ -n "$EXTERNAL_DNS_IP" ] && DNS_SRV="$EXTERNAL_DNS_IP"
    ADDED_CNT=0
    SKIP_CNT=0
    ERR_CNT=0
    OLD_IFS="$IFS"
    IFS='
'
    for raw in $TEXT; do
      line="$(printf '%s' "$raw" | tr -d '\r' | sed 's/#.*//;s/^[ \t]*//;s/[ \t]*$//')"
      [ -z "$line" ] && continue
      if fsr_valid_ipv4_or_cidr "$line"; then
        if fsr_clean_list "$TARGET_FILE" | grep -Fx "$line" >/dev/null 2>&1; then
          SKIP_CNT=$((SKIP_CNT + 1))
        else
          if [ -n "$GRP" ]; then
            printf '%s # %s\n' "$line" "$GRP" >> "$TARGET_FILE" || config_error
          else
            printf '%s\n' "$line" >> "$TARGET_FILE" || config_error
          fi
          ADDED_CNT=$((ADDED_CNT + 1))
        fi
      elif [ "$LIST" = "custom" ]; then
        DOM="$(printf '%s' "$line" | sed 's|^https\?://||;s|/.*$||;s|:.*$||' | tr 'A-Z' 'a-z')"
        if printf '%s' "$DOM" | awk '/^[a-z0-9]([a-z0-9.-]*[a-z0-9])?\.[a-z][a-z]+$/ { ok=1 } END { exit (ok ? 0 : 1) }'; then
          if [ "$VERIFY" = true ]; then
            IPS="$(fsr_geo_lookup "$DOM" | awk 'NR<=6 {print $2}')"
          else
            IPS="$(site_dns_ipv4 "$DOM" "$DNS_SRV" 6)"
          fi
          if [ -n "$IPS" ]; then
            LBL="${GRP:-$DOM}"
            for ip in $IPS; do
              fsr_valid_ipv4_or_cidr "$ip" || continue
              if [ "$VERIFY" = true ]; then VERIFY_IPS="${VERIFY_IPS:+$VERIFY_IPS }$ip"; fi
              if fsr_clean_list "$TARGET_FILE" | grep -Fx "$ip" >/dev/null 2>&1; then
                SKIP_CNT=$((SKIP_CNT + 1))
              else
                printf '%s # %s (%s)\n' "$ip" "$LBL" "$DOM" >> "$TARGET_FILE" || config_error
                ADDED_CNT=$((ADDED_CNT + 1))
              fi
            done
          else
            ERR_CNT=$((ERR_CNT + 1))
          fi
        else
          ERR_CNT=$((ERR_CNT + 1))
        fi
      else
        ERR_CNT=$((ERR_CNT + 1))
      fi
    done
    IFS="$OLD_IFS"
    set +f
    if [ "$ADDED_CNT" -gt 0 ] ||
       { [ "$VERIFY" = true ] && [ -n "$VERIFY_IPS" ] && ! site_warp_covered "$VERIFY_IPS"; }; then
      if fsr_warp_link_up "$(fsr_route_iface)"; then
        if ! "$FSR_SCRIPTS/routes-sync.sh" up >/dev/null 2>&1; then
          printf '{"ok":false,"error":"Записи добавлены в %s.list, но не удалось применить маршруты"}\n' "$LIST"
          exit 0
        fi
      fi
      fsr_log "bulk_add ($LIST, group=${GRP:-none}): +$ADDED_CNT, skip=$SKIP_CNT, err=$ERR_CNT"
    fi
    verified=false
    if [ "$VERIFY" = true ] && [ "$ERR_CNT" = 0 ] && site_warp_covered "$VERIFY_IPS"; then verified=true; fi
    printf '{"ok":true,"added":%d,"skipped":%d,"errors":%d,"armed":true,"arm_token":"%s","warp_routed":%s}\n' "$ADDED_CNT" "$SKIP_CNT" "$ERR_CNT" "$_atok" "$verified"
    ;;
  preset_delete_group)
    BODY="$(read_post_body)"
    LIST="$(printf '%s' "$BODY" | jq -r '.name // "custom"' 2>/dev/null)"
    GRP="$(printf '%s' "$BODY" | jq -r '.group // ""' 2>/dev/null | tr -d '\r\n')"
    case "$LIST" in
      custom|exclude_clients) ;;
      *) printf '{"ok":false,"error":"Недопустимый список"}\n'; exit 0 ;;
    esac
    TARGET_FILE="$FSR_PRESETS/$LIST.list"
    [ -f "$TARGET_FILE" ] && [ -n "$GRP" ] || { printf '{"ok":false,"error":"Группа не найдена"}\n'; exit 0; }
    require_checkpoint_and_arm "Перед удалением группы $GRP"
    TMP="$TARGET_FILE.tmp.$$"
    awk -v g="$GRP" '
      {
        idx = index($0, "#");
        cmt = (idx > 0) ? substr($0, idx + 1) : "";
        sub(/^[ \t]+/, "", cmt); sub(/[ \t\r]+$/, "", cmt);
        # Group key is text before " ("
        p = index(cmt, " (");
        gkey = (p > 0) ? substr(cmt, 1, p - 1) : cmt;
        if (gkey == g) next;
        print $0;
      }
    ' "$TARGET_FILE" > "$TMP" && mv "$TMP" "$TARGET_FILE" || config_error
    apply_list_routes
    fsr_log "deleted group from $LIST.list: $GRP"
    printf '{"ok":true,"group":%s,"armed":true,"arm_token":"%s"}\n' "$(printf '%s' "$GRP" | jq -Rs .)" "$_atok"
    ;;
  detect_dns)
    _det="$(fsr_detect_ext_dns)"
    if [ -n "$_det" ]; then
      printf '{"ok":true,"ip":%s}\n' "$(printf '%s' "$_det" | jq -Rs .)"
    else
      printf '{"ok":false,"error":"Внешний DNS в настройках роутера не обнаружен"}\n'
    fi
    ;;
  test_ai_providers)
    _tmp_p="$FSR_RUN/doh-test.$$.tsv"
    : > "$_tmp_p"
    for row in \
      "comss|Comss.one|https://dns.comss.one/dns-query" \
      "dns-ai|DNS-AI|https://dns.dns-ai.ru/dns-query" \
      "geohide-eu|GeoHide EU|https://eu.geohide.ru/dns-query" \
      "astracat|AstraCat|https://dns.astracat.ru/dns-query" \
      "magicdns|MagicDNS|https://dns.magicdns.ru/dns-query" \
      "dagami|Dagami|https://dns.dagami.ru/dns-query"
    do
      _id="$(printf '%s' "$row" | cut -d'|' -f1)"
      _nm="$(printf '%s' "$row" | cut -d'|' -f2)"
      _url="$(printf '%s' "$row" | cut -d'|' -f3)"
      _res="$(curl -q --proto '=https' --proto-redir '=https' -s -o /dev/null -w '%{http_code} %{time_total}' -m 3 -H 'Accept: application/dns-message' "$_url?dns=AAABAAABAAAAAAAABm9wZW5haQNjb20AAAEAAQ" 2>/dev/null || echo '000 0')"
      _code="$(printf '%s' "$_res" | awk '{print $1}')"
      _ms="$(printf '%s' "$_res" | awk '{printf "%d", ($2 + 0) * 1000}')"
      _ok=0
      [ "$_code" = "200" ] && _ok=1
      printf '%s\t%s\t%s\t%d\t%d\n' "$_id" "$_nm" "$_code" "$_ms" "$_ok" >> "$_tmp_p"
    done
    jq -Rs '
      split("\n")
      | map(select(length > 0) | split("\t") | {id: .[0], name: .[1], code: .[2], ms: (.[3]|tonumber), ok: (.[4] == "1")})
      | sort_by((if .ok then 0 else 1 end), .ms)
      | {ok: true, best: (map(select(.ok))[0].id // ""), providers: .}
    ' < "$_tmp_p"
    rm -f "$_tmp_p"
    ;;
  rec_ignore)
    BODY="$(read_post_body)"
    TGT="$(printf '%s' "$BODY" | jq -r '.target // ""' 2>/dev/null | tr 'A-Z' 'a-z' | tr -cd 'a-z0-9.-')"
    [ -n "$TGT" ] || { printf '{"ok":false,"error":"Пустой домен"}\n'; exit 0; }
    mkdir -p "$FSR_ETC" || config_error
    touch "$FSR_ETC/ignored_recs.list" || config_error
    grep -Fx "$TGT" "$FSR_ETC/ignored_recs.list" >/dev/null 2>&1 || printf '%s\n' "$TGT" >> "$FSR_ETC/ignored_recs.list" || config_error
    printf '{"ok":true,"target":%s}\n' "$(printf '%s' "$TGT" | jq -Rs .)"
    ;;
  warp_auto_failover)
    BODY="$(read_post_body)"
    EN="$(printf '%s' "$BODY" | jq -r '.enable // 0' 2>/dev/null)"
    case "$EN" in 1|true) EN=1 ;; *) EN=0 ;; esac
    fsr_set_conf WARP_AUTO_FAILOVER "$EN" || config_error
    fsr_log "warp_auto_failover -> $EN"
    printf '{"ok":true,"enable":%s}\n' "$EN"
    ;;
  warp_reconnect)
    restart_tunnel
    ;;
  warp_register)
    fsr_usque_owned || api_error "409 Conflict" unmanaged "WARP is not managed by FSR"
    [ -x "$FSR_USQUE_BIN" ] || api_error "409 Conflict" missing_usque "usque is not installed"
    [ ! -s "$FSR_USQUE_DIR/config.json" ] || api_error "409 Conflict" already_registered "WARP profile already exists"
    mkdir -p "$FSR_USQUE_DIR" || api_error "500 Internal Server Error" config_failed "Cannot create usque directory"
    chmod 700 "$FSR_USQUE_DIR" 2>/dev/null || true
    _reg="$FSR_RUN/usque-reg.log"
    [ ! -L "$_reg" ] && { [ ! -e "$_reg" ] || [ -f "$_reg" ]; } || api_error "500 Internal Server Error" config_failed "Unsafe registration log path"
    _proxy=""
    if fsr_opera_status 2>/dev/null | jq -e '.running==true and (.mode=="local_proxy" or .mode=="tun" or .mode=="transparent")' >/dev/null 2>&1; then _proxy="http://127.0.0.1:18080"; fi
    (
      umask 077
      cd "$FSR_USQUE_DIR" || exit 1
      rm -f "$_reg"
      if [ -n "$_proxy" ]; then HTTPS_PROXY="$_proxy" "$FSR_USQUE_BIN" register -a </dev/null >"$_reg" 2>&1 & else "$FSR_USQUE_BIN" register -a </dev/null >"$_reg" 2>&1 & fi
      _rpid=$!; _w=0
      while kill -0 "$_rpid" 2>/dev/null && [ "$_w" -lt 25 ]; do sleep 1; _w=$((_w + 1)); done
      if kill -0 "$_rpid" 2>/dev/null; then kill "$_rpid" 2>/dev/null || true; sleep 1; kill -9 "$_rpid" 2>/dev/null || true; fi
      wait "$_rpid" 2>/dev/null || true
    )
    [ -s "$FSR_USQUE_DIR/config.json" ] || api_error "502 Bad Gateway" register_failed "WARP registration failed"
    chmod 600 "$FSR_USQUE_DIR/config.json" 2>/dev/null || true
    fsr_restart_usque >/dev/null 2>&1 || api_error "502 Bad Gateway" restart_failed "Cannot start WARP"
    response_headers
    printf '{"ok":true,"service":"usque","registered":true,"via_proxy":%s}\n' "$([ -n "$_proxy" ] && echo true || echo false)"
    ;;
  set_transport)
    require_managed_tunnel
    BODY="$(read_post_body)"
    TR="$(printf '%s' "$BODY" | jq -ser '
      select(length==1) | .[0].transport |
      select(.=="auto" or .=="h3" or .=="h2" or .=="awg")
    ' 2>/dev/null)" || api_error "400 Bad Request" bad_transport "Expected auto, h3, h2 or awg"
    if [ "$TR" = awg ]; then
      [ ! -e "$FSR_RUN/arm.state" ] || api_error "409 Conflict" busy "Network change pending"
      fsr_warp_cli_installed || api_error "409 Conflict" missing_cli "Install warp-cli first"
      [ ! -L "$FSR_USQUE_DIR/awg.json" ] || config_error
      if [ "$USQUE_TRANSPORT" = awg ]; then
        fsr_awg_ready || api_error "409 Conflict" awg_unavailable "No verified AWG tunnel"
        response_headers
        echo '{"ok":true,"transport":"awg"}'
        exit 0
      fi
      _previous_pid="$(fsr_warp_process_pid)" || _previous_pid=""
      _exit_start="$(awk '{print int($1)}' /proc/uptime 2>/dev/null)" || config_error
      require_checkpoint_and_arm "Перед переходом WARP на AWG" awg
      fsr_set_conf USQUE_TRANSPORT awg || config_error
      fsr_load_conf
      rm -f "$FSR_RUN/awg-failed" "$FSR_RUN/usque-loc" "$FSR_RUN/usque-fails" || config_error
      # No arm token leaves the CGI until the NEW process has published a
      # verified trace for this ifindex and the routing table is installed.
      if ! fsr_restart_usque >/dev/null 2>&1 || ! fsr_exit_wait "$_previous_pid" "$_exit_start" ||
         ! fsr_exit_routes || ! fsr_awg_ready; then
        # Restore promptly on a definite failure. Keep the independent timer
        # live if the CGI dies or service recovery itself fails.
        if "$FSR_SCRIPTS/rollback.sh" "$_cp" awg >/dev/null 2>&1 &&
           [ "$(awk '{print $1}' "$FSR_RUN/arm.state")" = "$_atok" ] && rm "$FSR_RUN/arm.state"; then
          api_error "502 Bad Gateway" awg_reverted "AWG was not verified. Previous MASQUE settings restored."
        fi
        api_error "502 Bad Gateway" awg_rollback "AWG was not verified. Automatic rollback is armed."
      fi
    else
      require_checkpoint_and_arm "Перед сменой транспорта WARP ($TR)"
      fsr_set_conf USQUE_TRANSPORT "$TR" || config_error
      fsr_load_conf
      rm -f "$FSR_RUN/usque-candidate" "$FSR_RUN/warp-probe.json" "$FSR_RUN/awg-failed" || config_error
      if [ "$TR" = h2 ]; then fsr_warp_state usque-mode h2 || config_error
      else fsr_warp_state usque-mode h3 || config_error; fi
      fsr_restart_usque >/dev/null 2>&1 || api_error "502 Bad Gateway" restart_failed "Cannot restart WARP"
    fi
    fsr_log "USQUE_TRANSPORT -> $TR"
    response_headers
    printf '{"ok":true,"transport":"%s","armed":true,"arm_token":"%s"}\n' "$TR" "$_atok"
    ;;
  probe_site)
    BODY="$(read_post_body)"
    RAW_D="$(printf '%s' "$BODY" | jq -r '.domain // ""' 2>/dev/null | tr -d '\r\n' | sed 's/^[ \t]*//;s/[ \t]*$//')"
    DOM="$(printf '%s' "$RAW_D" | sed 's|^https\?://||;s|/.*$||;s|:.*$||' | tr 'A-Z' 'a-z')"
    if ! printf '%s' "$DOM" | awk '/^[a-z0-9]([a-z0-9.-]*[a-z0-9])?\.[a-z][a-z]+$/ { ok=1 } END { exit (ok ? 0 : 1) }'; then
      printf '{"ok":false,"error":"Введите корректный домен (например: x.com)"}\n'
      exit 0
    fi

    # Probe simple URL paths too (notably /brawlstars). Never persist a
    # query, fragment or credentials, and never treat a path as a preset.
    PAGE="https://$DOM"
    # The Brawl Stars catalog entry checks the same page as the game link.
    # Keep this hint deliberately narrower than the manually pasted URL.
    if [ "$RAW_D" = store.supercell.com ] && [ "$(printf '%s' "$BODY" | jq -r '.path // ""' 2>/dev/null)" = /brawlstars ]; then
      PAGE="$PAGE/brawlstars"
    fi
    _input="${RAW_D#*://}"
    case "$_input" in
      */*)
        _path="/${_input#*/}"; _path="${_path%%\?*}"; _path="${_path%%\#*}"
        case "$_path" in *[!a-zA-Z0-9/._~-]*|*..*|//*) ;;
          *) if [ "${#_path}" -le 256 ]; then PAGE="$PAGE$_path"; fi ;;
        esac ;;
    esac

    # 1. DNS check
    DNS_SRV="127.0.0.1"
    [ -n "$EXTERNAL_DNS_IP" ] && DNS_SRV="$EXTERNAL_DNS_IP"
    DNS_IPS="$(site_dns_ipv4 "$DOM" "$DNS_SRV" 4 | tr '\n' ' ' | sed 's/ $//')"
    DNS_ST="ok"
    DNS_DET="$DNS_IPS (через $DNS_SRV)"
    if [ -z "$DNS_IPS" ]; then
      DNS_ST="fail"
      DNS_DET="не удалось разрешить через $DNS_SRV"
    else
      case "$DNS_IPS" in
        0.0.0.0*|127.0.0.*)
          DNS_ST="fail"
          DNS_DET="заглушка ($DNS_IPS) — блокировка на уровне DNS"
          ;;
      esac
    fi

    # 2. Check if already routed via WARP (ip route get checks real kernel routing!)
    IFACE="${USQUE_IFACE:-usque0}"
    FIRST_IP="$(printf '%s' "$DNS_IPS" | awk '{print $1}')"
    IN_WARP=0
    # Match a whole label, not a suffix of another host in the same service.
    if [ -r "$FSR_PRESETS/custom.list" ] && awk -F '[[:space:]#()]+' -v d="$DOM" '
      { for (i=1; i<=NF; i++) if (tolower($i)==d) { found=1; exit } }
      END { exit !found }
    ' "$FSR_PRESETS/custom.list" 2>/dev/null; then
      IN_WARP=1
    fi
    ROUTED_VIA_WARP=0
    if [ -n "$FIRST_IP" ] && ip route get "$FIRST_IP" 2>/dev/null | grep -q "dev $IFACE"; then
      ROUTED_VIA_WARP=1
    fi

    umask 077
    _html_tmp="$(mktemp "$FSR_RUN/probe.XXXXXX")" || api_error "500 Internal Server Error" probe_failed "Cannot prepare site check"
    trap 'rm -f "$_html_tmp"' 0
    trap 'exit 1' HUP INT TERM
    DIR_GEO=0; DIR_RC=0; WARP_RC=0; _opera_rc=0
    if [ "$ROUTED_VIA_WARP" = "1" ]; then
      DIR_ST="skip"
      DIR_CODE="000"
      DIR_DET="сейчас идёт через WARP ($IFACE) — для прямой проверки верните сайт в D2K"
    else
      site_http -4 --noproxy '*'
      DIR_CODE=$SITE_CODE; DIR_RC=$SITE_RC; DIR_GEO=$SITE_GEO
      DIR_ST=$SITE_ST; DIR_DET=$SITE_DET
    fi

    site_d2k_state

    # 3. WARP (usque0) check + auto-discover linked CDN domains (CSS/JS/images)
    WARP_ST="skip"
    WARP_DET="туннель $IFACE не поднят"
    WARP_CODE="000"
    WARP_GEO=0
    CDN_DOMS=""
    if ip link show "$IFACE" >/dev/null 2>&1; then
      site_http --interface "$IFACE" -4 --noproxy '*'
      WARP_CODE=$SITE_CODE; WARP_RC=$SITE_RC; WARP_GEO=$SITE_GEO
      WARP_ST=$SITE_ST; WARP_DET=$SITE_DET
      if [ "$WARP_ST" = ok ]; then
        # Extract linked CSS/JS asset domains (skip analytics/trackers and self)
        if [ -s "$_html_tmp" ]; then
          CDN_DOMS="$(grep -oE 'https?://[a-zA-Z0-9.-]+\.[a-zA-Z]{2,}/[^"'"'"' <>]+\.(css|js)' "$_html_tmp" 2>/dev/null \
            | sed 's|^https\?://||;s|/.*||' | tr 'A-Z' 'a-z' | sort -u \
            | grep -vF "$DOM" \
            | grep -viE 'yandex|google-analytics|googletagmanager|doubleclick|facebook\.net|mc\.|counter|metrica|liveinternet' \
            | head -n 4 | tr '\n' ' ' | sed 's/ $//')"
        fi
      fi

    fi
    OP_CODE=000; OP_ST=skip; OP_DET=""; OP_GEO=0; IN_GEO=0
    # Fall back only for a missing listener or no HTTP response. A real
    # denial, server error or region warning is evidence, not a retry.
    _op_probed=0
    if site_opera_proxy; then _op_probed=1; fi
    if fsr_opera_tun_up; then
      if fsr_geo_live | grep -Fxq "$DOM"; then IN_GEO=1; fi
      if [ "$_op_probed" = 0 ] || [ "$SITE_CODE" = 000 ]; then
        site_http --interface opera0 -4 --noproxy '*'
        _op_probed=1
      fi
    fi
    if [ "$_op_probed" = 1 ]; then
      OP_CODE=$SITE_CODE; _opera_rc=$SITE_RC; OP_GEO=$SITE_GEO
      OP_ST=$SITE_ST; OP_DET=$SITE_DET
    fi
    # A header alone does not prove success. Do not turn a missing probe,
    # DNS/TLS failure or WAF page into a one-click change of network policy.
    POSSIBLE_GEO=0
    WARP_ROUTED=false
    if [ "$DNS_ST" = ok ]; then
      if site_blocked "$DIR_ST" "$DIR_CODE" "$DIR_RC" &&
         site_blocked "$WARP_ST" "$WARP_CODE" "$WARP_RC" &&
         site_reachable "$OP_ST" "$OP_CODE" && [ "$OP_GEO" = 0 ]; then
        POSSIBLE_GEO=1
      fi
      if site_warp_covered "$DNS_IPS"; then WARP_ROUTED=true; fi
    fi
    COMMON=""
    if [ "$DIR_CODE" = "$WARP_CODE" ] && [ "$DIR_CODE" = "$OP_CODE" ] &&
       [ "$DIR_RC:$WARP_RC:$_opera_rc" = 0:0:0 ] && [ "$DIR_GEO:$WARP_GEO:$OP_GEO" = 0:0:0 ]; then
      case "$DIR_CODE" in
        400|401|404|405) COMMON=api ;;
        403) COMMON=waf ;;
      esac
    fi

    # Add known companion CDN domains for popular JS-heavy sites
    case "$DOM" in
      rutracker.org|*.rutracker.org) printf '%s' "$CDN_DOMS" | grep -q 'static.rutracker.cc' || CDN_DOMS="$CDN_DOMS static.rutracker.cc" ;;
      x.com|*.x.com|twitter.com) CDN_DOMS="api.x.com abs.twimg.com pbs.twimg.com video.twimg.com" ;;
      instagram.com|*.instagram.com) CDN_DOMS="static.cdninstagram.com scontent.cdninstagram.com" ;;
    esac
    CDN_DOMS="$(printf '%s' "$CDN_DOMS" | awk '{for(i=1;i<=NF;i++) if(!seen[$i]++){out=out (out?" ":"") $i}} END{print out}')"
    CDN_JSON="$(if [ -n "$CDN_DOMS" ]; then printf '%s\n' $CDN_DOMS | jq -R . | jq -cs .; else echo '[]'; fi)"

    # Smart recommendation engine
    REC_ACTION="ok"
    REC_TITLE="Сайт доступен напрямую"
    REC_TEXT="DNS и прямой канал отвечают штатно. Дополнительные правила не требуются."
    PRIMARY_CODE=$DIR_CODE
    if [ "$DIR_ST" = skip ]; then PRIMARY_CODE=$WARP_CODE; fi
    if [ "$PRIMARY_CODE" -ge 500 ]; then
      REC_ACTION="server_error"
      REC_TITLE="Сервер вернул ошибку HTTP $PRIMARY_CODE"
      REC_TEXT="Сервис временно недоступен. Повторите проверку позже."
    elif [ "$DNS_ST" = "fail" ] && [ "$DIR_ST" != warn ]; then
      REC_ACTION="dns"
      REC_TITLE="Проблема на уровне DNS"
      REC_TEXT="Домен не разрешается или отдаётся заглушка. Проверьте настройки внешнего DNS / SmartDNS или смените DoH-провайдера."
    elif [ "$DIR_ST:$DIR_CODE" = fail:000 ] && [ "$D2K_SEARCH" != null ]; then
      POSSIBLE_GEO=0
      REC_ACTION="d2k_searching"
      REC_TITLE="Идёт подбор D2K"
      REC_TEXT="D2K сейчас подбирает стратегию для этого сайта. Подождите 1–2 минуты и нажмите «Проверить» ещё раз — часто после подбора сайт начинает работать напрямую без WARP."
    elif [ -n "$COMMON" ]; then
      REC_ACTION="$COMMON"
      DIR_ST=ok; WARP_ST=ok; OP_ST=ok
      if [ "$COMMON" = api ]; then
        REC_TITLE="Сервер отвечает (API)"
        REC_TEXT="Все три канала получили одинаковый ответ. Для этого адреса могут требоваться авторизация или другой запрос."
      else
        REC_TITLE="Защита сайта (WAF), не геоблок"
        REC_TEXT="По всем трём каналам получен HTTP 403 без указания страны. Смена маршрута не помогла."
      fi
    elif [ "$POSSIBLE_GEO" = 1 ]; then
      REC_ACTION="geoblock"
      REC_TITLE="Сайт открывается через Opera"
      REC_TEXT="Оба других канала получили запрет или не дождались ответа."
    elif [ "$ROUTED_VIA_WARP" = "1" ]; then
      REC_ACTION="in_warp"
      REC_TITLE="Сайт уже работает через WARP"
      if [ -n "$CDN_DOMS" ]; then
        REC_TEXT="Основной домен идёт через WARP ($WARP_DET). Если страница открывается голым текстом без стилей и картинок — добавьте в WARP его связанные домены оформления: $CDN_DOMS."
      else
        REC_TEXT="Домен уже направлен через WARP ($WARP_DET). Чтобы проверить, заработал ли он напрямую в D2K, нажмите «Вернуть в D2K» и повторите проверку."
      fi
    elif [ "$DIR_ST:$DIR_CODE" = fail:000 ] && site_reachable "$WARP_ST" "$WARP_CODE"; then
      REC_ACTION="warp"
      REC_TITLE="Сайт открывается через WARP"
      REC_TEXT="Напрямую нет ответа. Возможна фильтрация трафика провайдером."
    elif [ "$DIR_ST" = warn ]; then
      if [ "$DIR_GEO" = 1 ]; then
        REC_ACTION="geoblock"
        REC_TITLE="Вероятная гео-блокировка (HTTP $DIR_CODE)"
        REC_TEXT="Попробуйте выход с зарубежным IP в стране, где сайт доступен."
      elif [ "$DIR_CODE" = 403 ]; then
        REC_ACTION="denied"
        REC_TITLE="Сайт отказал в доступе (HTTP 403)"
        REC_TEXT="Причина не подтверждена. Возможны авторизация, защита от ботов или гео-ограничение."
      else
        REC_ACTION="http"
        REC_TITLE="Ошибка HTTP"
        REC_TEXT="Сервер ответил с ошибкой. Для некоторых адресов нужен вход или специальный запрос API."
      fi
      if [ "$REC_ACTION" != http ] && site_reachable "$WARP_ST" "$WARP_CODE"; then
        REC_ACTION="warp"
        REC_TITLE="Сайт открывается через WARP"
        REC_TEXT="Напрямую сайт возвращает HTTP $DIR_CODE, а через WARP открывается (HTTP $WARP_CODE). Добавьте домен в WARP."
      fi
    elif [ "$D2K_CUT16" = "1" ] && site_reachable "$WARP_ST" "$WARP_CODE"; then
      REC_ACTION="d2k_signal"
      REC_TITLE="ТСПУ режет поток (16 КБ) — лучше в WARP"
      REC_TEXT="Заголовок может открываться, но D2K зафиксировал обрыв по объёму (~16 КБ). Заверните домен${CDN_DOMS:+ вместе с CDN ($CDN_DOMS)} в WARP."

    elif [ "$DIR_ST" = "fail" ]; then
      REC_ACTION="d2k"
      REC_TITLE="Недоступен и напрямую, и через WARP"
      REC_TEXT="Возможен сбой на стороне самого сайта или временный подбор в D2K. Подождите 2–3 минуты или проверьте журнал D2K."
    elif [ "$DIR_ST" = "ok" ] && [ "$D2K_ST" = "warn" ]; then
      REC_ACTION="d2k_signal"
      REC_TITLE="Работает через D2K, но ТСПУ активен"
      REC_TEXT="D2K подобрал обход, однако на линии есть сигналы ТСПУ. Если страница грузится долго или без картинок — заверните домен${CDN_DOMS:+ и его CDN ($CDN_DOMS)} в WARP."
    fi

    fsr_log "probe_site $DOM: dns=$DNS_ST dir=$DIR_ST warp=$WARP_ST in_warp=$IN_WARP cdn=$CDN_DOMS rec=$REC_ACTION"
    jq -cn \
      --arg dom "$DOM" \
      --argjson in_warp "$IN_WARP" --argjson routed "$WARP_ROUTED" \
      --argjson dir_rc "$DIR_RC" --argjson warp_rc "$WARP_RC" \
      --argjson geo "$DIR_GEO" --argjson warp_geo "$WARP_GEO" --argjson possible "$POSSIBLE_GEO" \
      --argjson in_geo "$IN_GEO" --argjson op_geo "$OP_GEO" \
      --arg op "$OP_ST" --arg op_det "$OP_DET" --arg op_code "${OP_CODE:-000}" \
      --arg dir_code "${DIR_CODE:-000}" --arg warp_code "${WARP_CODE:-000}" \
      --argjson cdn "$CDN_JSON" \
      --arg dns_st "$DNS_ST" --arg dns_det "$DNS_DET" \
      --arg dir_st "$DIR_ST" --arg dir_det "$DIR_DET" \
      --arg warp_st "$WARP_ST" --arg warp_det "$WARP_DET" \
      --arg d2k_st "$D2K_ST" --arg d2k_det "$D2K_DET" --argjson search "$D2K_SEARCH" \
      --arg rec_act "$REC_ACTION" --arg rec_title "$REC_TITLE" --arg rec_text "$REC_TEXT" \
      '{
        ok: true,
        domain: $dom,
        in_warp: ($in_warp == 1),
        warp_routed: $routed,
        geoblock: ($geo == 1),
        warp_geoblock: ($warp_geo == 1),
        possible_geoblock: ($possible == 1),
        in_geo: ($in_geo == 1),
        opera_geoblock: ($op_geo == 1),
        d2k_searching: ($search != null),
        d2k_phase: $search.phase,
        d2k_step: $search.step,
        cdn_domains: $cdn,
        action: $rec_act,
        title: $rec_title,
        recommendation: $rec_text,
        checks: ([
          {id:"dns", title:"DNS-резолв", status:$dns_st, detail:$dns_det},
          {id:"direct", title:"Напрямую (WAN + D2K)", status:$dir_st, detail:$dir_det, http_code:$dir_code, timed_out:($dir_rc==28)},
          {id:"warp", title:"Через WARP (usque0)", status:$warp_st, detail:$warp_det, http_code:$warp_code, timed_out:($warp_rc==28)},
          {id:"d2k", title:"Состояние в D2K", status:$d2k_st, detail:$d2k_det}
        ] + (if $op=="skip" then [] else
          [{id:"opera", title:"Opera (opera0)", status:$op, detail:$op_det, http_code:$op_code}] end))
      }'
    ;;
  d2k_fallback_record)
    BODY="$(read_post_body)"
    DOM="$(printf '%s' "$BODY" | jq -r '.domain // ""' 2>/dev/null | tr 'A-Z' 'a-z' | tr -cd 'a-z0-9.-')"
    RSN="$(printf '%s' "$BODY" | jq -r '.reason // "Не открывался напрямую"' 2>/dev/null | tr '\t\r\n' '   ')"
    BOX="$(printf '%s' "$BODY" | jq -r '.boxes // ""' 2>/dev/null | tr '\t\r\n' '   ')"
    [ -n "$DOM" ] || { printf '{"ok":false,"error":"Пустой домен"}\n'; exit 0; }
    D2K_VER="$(cat /opt/d2k/release-id 2>/dev/null | tr -d '\r\n' || echo 'unknown')"
    TS_NOW="$(date '+%Y-%m-%d %H:%M' 2>/dev/null || echo '')"
    FB_FILE="$FSR_ETC/d2k_fallback.tsv"
    mkdir -p "$FSR_ETC" || config_error
    touch "$FB_FILE" || config_error
    TMP="$FB_FILE.tmp.$$"
    awk -F'\t' -v d="$DOM" '$2 != d { print }' "$FB_FILE" > "$TMP" || config_error
    printf '%s\t%s\t%s\t%s\t%s\n' "$TS_NOW" "$DOM" "$D2K_VER" "$RSN" "$BOX" >> "$TMP" || config_error
    mv "$TMP" "$FB_FILE" || config_error
    fsr_log "d2k_fallback recorded: $DOM ($RSN)"
    printf '{"ok":true,"domain":%s}\n' "$(printf '%s' "$DOM" | jq -Rs .)"
    ;;
  return_to_d2k)
    BODY="$(read_post_body)"
    DOM="$(printf '%s' "$BODY" | jq -r '.domain // ""' 2>/dev/null | tr 'A-Z' 'a-z' | tr -cd 'a-z0-9.-')"
    [ -n "$DOM" ] || { printf '{"ok":false,"error":"Пустой домен"}\n'; exit 0; }
    require_checkpoint_and_arm "Перед возвратом $DOM из WARP в D2K"
    # Remove matching lines from custom.list using literal substring match (not regex!)
    if [ -f "$FSR_PRESETS/custom.list" ]; then
      TMP="$FSR_PRESETS/custom.list.tmp.$$"
      awk -v d="$DOM" 'index(tolower($0), d) == 0 { print }' "$FSR_PRESETS/custom.list" > "$TMP" && mv "$TMP" "$FSR_PRESETS/custom.list" || config_error
    fi
    # Remove from d2k_fallback.tsv
    FB_FILE="$FSR_ETC/d2k_fallback.tsv"
    if [ -f "$FB_FILE" ]; then
      TMP2="$FB_FILE.tmp.$$"
      awk -F'\t' -v d="$DOM" '$2 != d { print }' "$FB_FILE" > "$TMP2" && mv "$TMP2" "$FB_FILE" || config_error
    fi
    apply_list_routes
    fsr_log "returned from WARP to D2K: $DOM"
    printf '{"ok":true,"armed":true,"arm_token":"%s","domain":%s}\n' "$_atok" "$(printf '%s' "$DOM" | jq -Rs .)"
    ;;
  d2k_issue_report)
    # Match one normalized hostname, never a substring. An invalid or empty
    # selector must not silently return the accumulated report.
    REPORT_HOST=""
    case "&${QUERY_STRING:-}&" in
      *'&domain='*|*'&domain&'*)
        REPORT_HOST="$(printf '%s\n' "$QUERY_STRING" | awk -F'&' '
          {for (i=1;i<=NF;i++) if ($i=="domain" || index($i,"domain=")==1) {
            count++; h=tolower(substr($i,8))
          }} END {if (count!=1 || !length(h)) exit 1; print h}')" &&
          [ "$(printf '%s\n' "$REPORT_HOST" | fsr_geo_filter)" = "$REPORT_HOST" ] ||
          api_error "400 Bad Request" bad_domain "Invalid report domain" ;;
    esac
    response_headers
    . "$FSR_SCRIPTS/d2k-report.sh"
    # Fixed locations only. The standard OpenWrt bridge also uses /opt/d2k.
    set -- /opt/d2k/log
    if [ "$FSR_PLATFORM" = openwrt ]; then
      set -- "$@" /tmp/d2k/log /tmp/d2k /var/log/d2k /var/log
    fi
    if REPORT_LOG="$(fsr_d2k_excerpt "$REPORT_HOST" "$@")"; then
      if [ -n "$REPORT_LOG" ]; then LOG_STATE=ok; else LOG_STATE=empty; fi
    else
      case "$?" in 2) LOG_STATE=missing ;; *) LOG_STATE=unavailable ;; esac
      REPORT_LOG=""
    fi
    MODEL="$(fsr_detect_model | fsr_d2k_filter fields | head -n 1)"
    ARCH="$(fsr_detect_arch | fsr_d2k_filter fields | head -n 1)"
    D2K_VER="$(head -n 1 /opt/d2k/release-id 2>/dev/null | fsr_d2k_filter fields)"
    D2K_MODE="$(awk -F= '/^MODE=/ {print $2; exit}' /opt/d2k/config 2>/dev/null | fsr_d2k_filter fields)"
    FB_FILE="$FSR_ETC/d2k_fallback.tsv"
    if [ ! -f "$FB_FILE" ] || [ -L "$FB_FILE" ]; then FB_FILE=/dev/null; fi
    report_rows() {
      fsr_d2k_filter rows "$REPORT_HOST" < "$FB_FILE"
    }
    # The offline panel localizes headings itself. Keep the original Markdown
    # contract for existing clients, with the exact same scope.
    if [ "$(query_param format)" = rows ]; then
      report_rows | jq -Rsc --arg domain "$REPORT_HOST" --arg model "$MODEL" --arg arch "$ARCH" \
        --arg log_state "$LOG_STATE" --arg log "$REPORT_LOG" \
        --arg version "$D2K_VER" --arg mode "$D2K_MODE" --arg at "$(date '+%Y-%m-%d %H:%M')" '
          {ok:true,domain:$domain,model:$model,arch:$arch,version:$version,mode:$mode,at:$at,
           log_state:$log_state,log_lines:($log | split("\n") | map(select(length>0))),
           rows:(split("\n") | map(select(length>0) | split("\t") |
             {domain:.[1],version:.[2],reason:.[3],boxes:.[4]}))}'
      exit 0
    fi
    MD="$( {
      if [ -n "$REPORT_HOST" ]; then echo "### D2K — $REPORT_HOST"
      else echo "### Сводка доменов, не сработавших в D2K (временно переведены в WARP)"; fi
      echo ""
      echo "- **Роутер:** $MODEL ($ARCH)"
      echo "- **Версия D2K:** \`$D2K_VER\` (режим \`$D2K_MODE\`)"
      echo "- **Дата отчёта:** $(date '+%Y-%m-%d %H:%M' 2>/dev/null)"
      echo ""
      echo '### Журнал D2K'
      echo '```text'
      case "$LOG_STATE" in
        ok) printf '%s\n' "$REPORT_LOG" ;;
        missing) echo "Файлы d2kc.log и d2kd.log не найдены или недоступны." ;;
        empty) echo "В конце журналов нет подходящих записей." ;;
        *) echo "Не удалось прочитать журнал D2K." ;;
      esac
      echo '```'
      echo ""
      echo "| Домен | Версия D2K | Симптом напрямую | Сигналы коробок ТСПУ |"
      echo "| --- | --- | --- | --- |"
      report_rows | awk -F'\t' '
        {printf "| `%s` | `%s` | %s | %s |\n", $2,$3,$4,($5!="" ? $5 : "—")}
        END {if (!NR) print "| *(нет сохранённых случаев)* | — | — | — |"}'
      echo ""
      echo "_Сформировано автоматически в панели FSR (личные IP и MAC очищены)._"
    } )"
    printf '{"ok":true,"markdown":%s}\n' "$(printf '%s' "$MD" | jq -Rs .)"
    ;;
  d2k_update_check)
    check_d2k_update
    if [ "$D2K_SUPPORTED" != true ]; then
      printf '{"ok":false,"error":"d2k-update.sh not found"}\n'
    elif [ "$D2K_FAILED" = true ]; then
      printf '{"ok":false,"error":"Не удалось проверить обновления D2K"}\n'
    else
      jq -cn --arg version "$D2K_VER" --argjson update "$D2K_UPDATE" \
        '{ok:true,version:$version,update:$update}'
    fi
    ;;

  set_profile)
    BODY="$(read_post_body)"
    PROF="$(printf '%s' "$BODY" | jq -r '.profile // ""' 2>/dev/null)"
    case "$PROF" in
      lite|standard|full)
        require_checkpoint_and_arm "Перед сменой профиля ($PROF)"
        GML="$(fsr_profile_gomemlimit "$PROF")"
        fsr_set_conf PROFILE "$PROF" || config_error
        fsr_set_conf GOMEMLIMIT_MB "$GML" || config_error
        # Both managed launchers read GOMEMLIMIT_MB from fsr.conf.
        fsr_log "profile switched to $PROF (GOMEMLIMIT=${GML}MiB)"
        printf '{"ok":true,"profile":"%s","gomemlimit_mb":%s,"armed":true,"arm_token":"%s"}\n' "$PROF" "$GML" "$_atok"
        ;;
      *)
        printf '{"ok":false,"error":"Invalid profile"}\n'
        ;;
    esac
    ;;
  service_restart)
    case "$SVC" in
      usque)
        restart_tunnel
        ;;
      lighttpd|uhttpd)
        if [ -x "$FSR_INIT" ]; then
          run_locked_background restart_panel_later
          fsr_log "service restart: $FSR_HTTPD"
          printf '{"ok":true,"service":"%s"}\n' "$FSR_HTTPD"
        else
          printf '{"ok":false,"error":"S96fsr not found"}\n'
        fi
        ;;
      smartdns)
        if [ -x "$FSR_SCRIPTS/smartdns-sync.sh" ]; then
          if "$FSR_SCRIPTS/smartdns-sync.sh" apply >/dev/null 2>&1; then
            fsr_log "service restart: FSR isolated smartdns"
            printf '{"ok":true,"service":"smartdns"}\n'
          else
            printf '{"ok":false,"error":"Не удалось перезапустить локальный SmartDNS FSR"}\n'
          fi
        else
          printf '{"ok":false,"error":"smartdns-sync.sh не найден"}\n'
        fi
        ;;
      *)
        printf '{"ok":false,"error":"Unknown service"}\n'
        ;;
    esac
    ;;
  log_clear)
    printf '' > "$FSR_LOG" || config_error
    fsr_log "журнал FSR очищен пользователем"
    printf '{"ok":true}\n'
    ;;
  log_verbose)
    BODY="$(read_post_body)"
    V="$(printf '%s' "$BODY" | jq -r '.verbose // 0' 2>/dev/null)"
    case "$V" in 1|true) V=1 ;; *) V=0 ;; esac
    fsr_set_conf FSR_LOG_VERBOSE "$V" || config_error
    fsr_log "подробный лог -> $V"
    printf '{"ok":true,"verbose":%s}\n' "$V"
    ;;
  resolve_add)
    BODY="$(read_post_body)"
    LIST="$(printf '%s' "$BODY" | jq -r '.list // "custom"' 2>/dev/null)"
    RAW_TGT="$(printf '%s' "$BODY" | jq -r '.target // ""' 2>/dev/null | tr -d '\r\n' | sed 's/^[ \t]*//;s/[ \t]*$//')"
    CMT="$(printf '%s' "$BODY" | jq -r '.comment // ""' 2>/dev/null | tr -d '\r\n#')"
    case "$LIST" in
      custom|exclude_clients) ;;
      *) printf '{"ok":false,"error":"Недопустимый список"}\n'; exit 0 ;;
    esac
    if [ -z "$RAW_TGT" ]; then
      printf '{"ok":false,"error":"Укажите домен, IP или CIDR"}\n'
      exit 0
    fi
    TARGET_FILE="$FSR_PRESETS/$LIST.list"
    [ ! -L "$TARGET_FILE" ] && [ ! -d "$TARGET_FILE" ] || config_error

    if fsr_valid_ipv4_or_cidr "$RAW_TGT"; then
      if fsr_clean_list "$TARGET_FILE" | grep -Fx "$RAW_TGT" >/dev/null 2>&1; then
        printf '{"ok":false,"error":"Эта запись уже есть в списке"}\n'
        exit 0
      fi
      require_checkpoint_and_arm "Перед добавлением в $LIST.list"
      if [ -n "$CMT" ]; then
        printf '%s # %s\n' "$RAW_TGT" "$CMT" >> "$TARGET_FILE" || config_error
      else
        printf '%s\n' "$RAW_TGT" >> "$TARGET_FILE" || config_error
      fi
      apply_list_routes
      fsr_log "added to $LIST.list: $RAW_TGT"
      printf '{"ok":true,"armed":true,"arm_token":"%s","added":[%s],"list":"%s"}\n' "$_atok" "$(printf '%s' "$RAW_TGT" | jq -Rs .)" "$LIST"
      exit 0
    fi

    # Domain resolution (only for custom.list)
    if [ "$LIST" != "custom" ]; then
      printf '{"ok":false,"error":"Для исключений LAN нужен IPv4-адрес устройства (например 192.168.1.50)"}\n'
      exit 0
    fi
    DOM="$(printf '%s' "$RAW_TGT" | sed 's|^https\?://||;s|/.*$||;s|:.*$||' | tr 'A-Z' 'a-z')"
    if ! printf '%s' "$DOM" | awk '/^[a-z0-9]([a-z0-9.-]*[a-z0-9])?\.[a-z][a-z]+$/ { ok=1 } END { exit (ok ? 0 : 1) }'; then
      printf '{"ok":false,"error":"Некорректный домен или IP/CIDR"}\n'
      exit 0
    fi
    DNS_SRV="127.0.0.1"
    [ -n "$EXTERNAL_DNS_IP" ] && DNS_SRV="$EXTERNAL_DNS_IP"
    IPS="$(site_dns_ipv4 "$DOM" "$DNS_SRV" 8)"
    if [ -z "$IPS" ]; then
      printf '{"ok":false,"error":"Не удалось определить IPv4 для домена %s"}\n' "$DOM"
      exit 0
    fi
    LABEL="$DOM"
    [ -n "$CMT" ] && LABEL="$DOM ($CMT)"
    ADDED=""
    for ip in $IPS; do
      fsr_valid_ipv4_or_cidr "$ip" || continue
      if fsr_clean_list "$TARGET_FILE" | grep -Fx "$ip" >/dev/null 2>&1; then
        continue
      fi
      [ -n "$ADDED" ] || require_checkpoint_and_arm "Перед добавлением адресов в $LIST.list"
      printf '%s # %s\n' "$ip" "$LABEL" >> "$TARGET_FILE" || config_error
      ADDED="$ADDED $ip"
    done
    if [ -z "$ADDED" ]; then
      printf '{"ok":false,"error":"Все IP домена %s уже есть в списке"}\n' "$DOM"
      exit 0
    fi
    apply_list_routes
    fsr_log "resolved $DOM ->$ADDED (custom.list)"
    ADDED_JSON="$(printf '%s\n' $ADDED | jq -R . | jq -cs .)"
    printf '{"ok":true,"armed":true,"arm_token":"%s","domain":%s,"added":%s,"list":"custom"}\n' "$_atok" "$(printf '%s' "$DOM" | jq -Rs .)" "$ADDED_JSON"
    ;;
  preset_delete)
    BODY="$(read_post_body)"
    LIST="$(printf '%s' "$BODY" | jq -r '.name // ""' 2>/dev/null)"
    ENTRY="$(printf '%s' "$BODY" | jq -r '.entry // ""' 2>/dev/null | tr -d '\r\n')"
    case "$LIST" in
      custom|exclude_clients) ;;
      *) printf '{"ok":false,"error":"Недопустимый список"}\n'; exit 0 ;;
    esac
    TARGET_FILE="$FSR_PRESETS/$LIST.list"
    if [ ! -f "$TARGET_FILE" ] || [ -z "$ENTRY" ]; then
      printf '{"ok":false,"error":"Запись не найдена"}\n'
      exit 0
    fi
    require_checkpoint_and_arm "Перед удалением из $LIST.list"
    TMP="$TARGET_FILE.tmp.$$"
    awk -v tgt="$ENTRY" '
      {
        ip = $0; sub(/#.*/, "", ip); gsub(/[ \t\r]+/, "", ip);
        if (ip == tgt) next;
        print $0;
      }
    ' "$TARGET_FILE" > "$TMP" && mv "$TMP" "$TARGET_FILE" || config_error
    apply_list_routes
    fsr_log "deleted from $LIST.list: $ENTRY"
    printf '{"ok":true,"armed":true,"arm_token":"%s","name":"%s","entry":%s}\n' "$_atok" "$LIST" "$(printf '%s' "$ENTRY" | jq -Rs .)"
    ;;
  smartdns)
    EXTIP="$(printf '%s' "$BODY" | jq -r '.external_dns_ip // ""' 2>/dev/null | tr -d ' \t\r\n')"
    AI_EN="$(printf '%s' "$BODY" | jq -r '.ai_enabled // ""' 2>/dev/null)"
    AI_PROV="$(printf '%s' "$BODY" | jq -r '.ai_provider // ""' 2>/dev/null)"
    DOH_EN="$(printf '%s' "$BODY" | jq -r '.doh_enabled // ""' 2>/dev/null)"
    GAM_EN="$(printf '%s' "$BODY" | jq -r '.gaming_enabled // ""' 2>/dev/null)"

    if [ -n "$EXTIP" ] && ! fsr_valid_ipv4_or_cidr "$EXTIP"; then
      printf '{"ok":false,"error":"Некорректный IP внешнего DNS"}\n'
      exit 0
    fi
    require_checkpoint_and_arm "Перед изменением настроек DNS"
    if [ -n "$SMODE" ]; then
      case "$SMODE" in
        external|local|system)
          fsr_set_conf SMARTDNS_MODE "$SMODE" || config_error
          if [ "$SMODE" = "local" ]; then
            fsr_set_conf MOD_SMARTDNS "1" || config_error
          else
            fsr_set_conf MOD_SMARTDNS "0" || config_error
          fi
          ;;
        *) printf '{"ok":false,"error":"Неверный режим DNS"}\n'; exit 0 ;;
      esac
    fi
    if [ -n "$EXTIP" ]; then fsr_set_conf EXTERNAL_DNS_IP "$EXTIP" || config_error; fi
    case "$AI_EN" in 1|true) fsr_set_conf SMARTDNS_AI_ENABLED "1" || config_error ;; 0|false) fsr_set_conf SMARTDNS_AI_ENABLED "0" || config_error ;; esac
    case "$DOH_EN" in 1|true) fsr_set_conf SMARTDNS_DOH_ENABLED "1" || config_error ;; 0|false) fsr_set_conf SMARTDNS_DOH_ENABLED "0" || config_error ;; esac
    case "$GAM_EN" in 1|true) fsr_set_conf SMARTDNS_GAMING_ENABLED "1" || config_error ;; 0|false) fsr_set_conf SMARTDNS_GAMING_ENABLED "0" || config_error ;; esac
    case "$AI_PROV" in
      comss|dns-ai|geohide-eu|astracat|magicdns|dagami) fsr_set_conf SMARTDNS_AI_PROVIDER "$AI_PROV" || config_error ;;
    esac
    fsr_load_conf
    if ! "$FSR_SCRIPTS/smartdns-sync.sh" apply >/dev/null 2>&1; then
      printf '{"ok":false,"error":"Не удалось запустить локальный SmartDNS (проверьте наличие пакета smartdns и порт %s)"}\n' "${SMARTDNS_PORT:-5354}"
      exit 0
    fi
    fsr_log "smartdns settings updated (mode=${SMODE:-keep}, provider=${AI_PROV:-keep})"
    printf '{"ok":true,"armed":true,"arm_token":"%s"}\n' "$_atok"
    ;;
  fsr_update_install|usque_update_install|smartdns_update_install|opera_install|warp_cli_install)
    [ -x "$FSR_SCRIPTS/updater.sh" ] || api_error "503 Service Unavailable" updater_missing "Updater is not installed"
    . "$FSR_SCRIPTS/updater.sh"
    if [ "$ACTION" = warp_cli_install ]; then
      require_managed_tunnel
      _component=warp-cli
    elif [ "$ACTION" = opera_install ]; then
      # This only places an inactive file. Enabling it or opting in to
      # failover is a separate guarded operation with a rollback timer.
      _component=opera
    else
      fsr_update_checkpoint() {
        [ ! -f "$FSR_RUN/arm.state" ] || api_error "409 Conflict" busy "Network change pending"
        require_checkpoint_and_arm "$1"
      }
      _component="${ACTION%_update_install}"
    fi
    _atok=""
    _rc=0
    fsr_update_locked "$_component" || _rc=$?
    if [ "$_rc" != 0 ]; then
      # A failure before mutation, or a fully restored binary, needs no delayed restart.
      case "$_component:$_rc" in
        *:9|usque:11|smartdns:14|smartdns:15|smartdns:16)
          [ -z "$_atok" ] || "$FSR_SCRIPTS/rollback-arm.sh" confirm "$_atok" >/dev/null 2>&1 || true ;;
      esac
      case "$_rc" in
        3) api_error "409 Conflict" updater_busy "An update or network change is in progress" ;;
        4) api_error "502 Bad Gateway" download_failed "Could not download the release or its checksums" ;;
        5) api_error "409 Conflict" unsupported "Component missing, unmanaged or unsupported on this device" ;;
        6) api_error "422 Unprocessable Entity" integrity_failed "SHA-256 verification failed" ;;
        7) api_error "422 Unprocessable Entity" unsafe_archive "Unsafe or invalid update archive" ;;
        8) api_error "500 Internal Server Error" backup_failed "Could not create a restore point. Check free disk space. Change canceled." ;;
        9) api_error "500 Internal Server Error" write_failed "Could not stage or replace update files" ;;
        10) api_error "409 Conflict" no_update "No newer compatible release" ;;
        11) api_error "500 Internal Server Error" restart_failed "Could not restart the updated service" ;;
        12|15) api_error "502 Bad Gateway" opkg_failed "SmartDNS package update failed" ;;
        13) api_error "500 Internal Server Error" recovery_failed "Could not restore usque automatically" ;;
        14) api_error "409 Conflict" foreign_dns "System SmartDNS is active. Update the package manually." ;;
        16) api_error "409 Conflict" unchanged "SmartDNS version did not change after upgrade" ;;
        17) api_error "502 Bad Gateway" dns_socket "Local SmartDNS is not listening on its configured port" ;;
        18) api_error "502 Bad Gateway" version_unknown "Could not verify the installed SmartDNS version" ;;
        19) [ "$_component" != opera ] || api_error "409 Conflict" already_installed "An Opera Proxy file already exists"
            api_error "409 Conflict" already_installed "The destination file already exists" ;;
        20) [ "$_component" != opera ] || api_error "422 Unprocessable Entity" invalid_binary "Opera Proxy size or architecture is invalid"
            api_error "422 Unprocessable Entity" invalid_binary "Invalid release asset or CPU architecture" ;;
        *) api_error "500 Internal Server Error" update_failed "Component update failed" ;;
      esac
    fi
    if [ "$_component" = fsr ]; then
      response_headers "202 Accepted"
      printf '{"ok":true,"started":true,"component":"fsr","armed":true,"arm_token":"%s"}\n' "$_atok"
    elif [ "$_component" = warp-cli ]; then
      response_headers
      echo '{"ok":true,"component":"warp-cli","installed":true,"verified":true}'
    elif [ "$_component" = opera ]; then
      response_headers
      printf '{"ok":true,"verified":%s,"opera":%s}\n' "$OPERA_VERIFIED" "$(fsr_opera_status)"
    else
      response_headers
      printf '{"ok":true,"updated":true,"component":"%s","armed":true,"arm_token":"%s"}\n' "$_component" "$_atok"
    fi
    ;;
  smartdns_update_check)
    . "$FSR_SCRIPTS/updater.sh"
    fsr_update_dns_item | jq -c '. + {ok:(.failed|not)}'
    ;;
  check_all_updates)
    . "$FSR_SCRIPTS/updater.sh"
    FSR_ITEM="$(fsr_update_github_item fsr)"
    check_d2k_update
    USQ_ITEM="$(fsr_update_github_item usque)"
    SD_ITEM="$(fsr_update_dns_item)"
    jq -cn --arg ts "$(date '+%H:%M:%S')" \
      --argjson panel "$FSR_ITEM" --argjson usque "$USQ_ITEM" --argjson dns "$SD_ITEM" \
      --arg ver "$D2K_VER" --argjson upd "$D2K_UPDATE" --argjson present "$D2K_PRESENT" \
      --argjson control "$D2K_CAN_INSTALL" \
      --argjson supported "$D2K_SUPPORTED" --argjson failed "$D2K_FAILED" '
      def text: if type=="string" then . else "" end;
      ($upd.current | text) as $cur |
      (if $cur!="" then $cur else $ver end) as $current |
      (if ($upd.latest|type)=="object" then ($upd.latest.release_id // $upd.latest.version)
       else ($upd.latest // $upd.version) end | text) as $latest |
      ($upd.busy=="installing") as $busy |
      ($supported and $control and ($failed|not) and
        ($upd.available==true or ($latest!="" and $current!="" and $latest!=$current))) as $offer |
      {ok:true,ts:$ts,items:[$panel,
        {id:"d2k", name:"D2K (DPI)", current:$current, latest:(if $latest!="" then $latest else $current end),
          update:$upd, available:$offer, controllable:$control, busy:$busy, failed:$failed,
          note:(if $busy then "Идёт установка обновления D2K..."
                elif $failed then "Не удалось проверить обновления D2K"
                elif ($present|not) then "D2K не установлен"
                elif ($supported|not) then "d2k-update.sh not found"
                elif ($control|not) then "D2K service is unavailable"
                elif $offer then "Доступно обновление D2K (\($latest))"
                else "Ночное автообновление D2K (03:00–05:00) активно" end)},
        $usque,$dns]}'
    ;;
  presets)
    if [ "${REQUEST_METHOD:-GET}" = "POST" ]; then
      set -f
      BODY="$(read_post_body)"
      FILE="$(printf '%s' "$BODY" | jq -r '.name // ""' 2>/dev/null)"
      if [ "$FILE" = geo_exit ]; then
        TARGET="$FSR_PRESETS/geo_exit.list"
        [ -d "$FSR_PRESETS" ] && [ ! -L "$FSR_PRESETS" ] && [ ! -L "$TARGET" ] &&
          { [ ! -e "$TARGET" ] || [ -f "$TARGET" ]; } || config_error
        CONTENT="$(printf '%s' "$BODY" | jq -ser '
          select(length==1) | .[0] | select(.name=="geo_exit") | .content
          | select(type=="string" and all(explode[]; .==9 or .==10 or .>=32))' 2>/dev/null)" ||
          api_error "400 Bad Request" bad_input "Invalid geo domains"
        printf '%s\n' "$CONTENT" | fsr_geo_filter >/dev/null ||
          api_error "400 Bad Request" bad_input "Invalid geo domains"
        [ ! -f "$FSR_RUN/arm.state" ] || api_error "409 Conflict" busy "Network change pending"
        require_checkpoint_and_arm "Перед правкой geo_exit.list"
        TMP="$(mktemp "$TARGET.tmp.XXXXXX")" || config_error
        if ! { printf '%s\n' "$CONTENT" > "$TMP" && chmod 600 "$TMP" && mv -f "$TMP" "$TARGET"; }; then
          rm -f "$TMP"
          config_error
        fi
        if fsr_opera_tun_up && ! "$FSR_SCRIPTS/routes-sync.sh" up >/dev/null 2>&1; then
          api_error "502 Bad Gateway" route_failed "List saved. Applying routes failed."
        fi
        fsr_log "preset updated: geo_exit.list"
        response_headers
        printf '{"ok":true,"name":"geo_exit","armed":true,"arm_token":"%s"}\n' "$_atok"
        exit 0
      fi
      DEFER_HEADERS=0; header_json
      CONTENT="$(printf '%s' "$BODY" | jq -r '.content // ""' 2>/dev/null)"
      case "$FILE" in
        custom|exclude_clients) ;;
        *) set +f; printf '{"ok":false,"error":"Read-only or invalid preset"}\n'; exit 0 ;;
      esac
      TARGET="$FSR_PRESETS/$FILE.list"
      [ ! -L "$TARGET" ] && [ ! -d "$TARGET" ] || config_error
      TMP="$(mktemp "$TARGET.tmp.XXXXXX")" || config_error
      BAD=""
      OLD_IFS="$IFS"
      IFS='
'
      for raw in $CONTENT; do
        line="$(printf '%s' "$raw" | tr -d '\r')"
        stripped="$(printf '%s' "$line" | awk '{sub(/#.*/,""); gsub(/[ \t]+/,""); print}')"
        if [ -z "$stripped" ]; then
          printf '%s\n' "$line" >> "$TMP" || config_error
        elif fsr_valid_ipv4_or_cidr "$stripped"; then
          printf '%s\n' "$line" >> "$TMP" || config_error
        else
          BAD="$stripped"
          break
        fi
      done
      IFS="$OLD_IFS"
      set +f
      if [ -n "$BAD" ]; then
        rm -f "$TMP"
        printf '{"ok":false,"error":%s}\n' "$(printf 'Некорректный IP/CIDR: %s' "$BAD" | jq -Rs .)"
        exit 0
      fi
      require_checkpoint_and_arm "Перед правкой $FILE.list"
      mv "$TMP" "$TARGET" || config_error
      if fsr_warp_link_up "$(fsr_route_iface)"; then
        if ! "$FSR_SCRIPTS/routes-sync.sh" up >/dev/null 2>&1; then
          printf '{"ok":false,"error":"Список сохранён, но не удалось применить маршруты"}\n'
          exit 0
        fi
      fi
      fsr_log "preset updated: $FILE.list"
      printf '{"ok":true,"name":"%s","armed":true,"arm_token":"%s"}\n' "$FILE" "$_atok"
    else
      response_headers
      NAME="$(query_param name)"
      case "$NAME" in
        telegram|youtube|iptv|custom|exclude_clients|geo_exit)
          CONTENT="$( [ ! -L "$FSR_PRESETS/$NAME.list" ] && cat "$FSR_PRESETS/$NAME.list" 2>/dev/null || echo '')"
          printf '{"ok":true,"name":"%s","content":%s}\n' "$NAME" "$(printf '%s' "$CONTENT" | jq -Rs .)"
          ;;
        *)
          E_CUSTOM="$(list_entries_json "$FSR_PRESETS/custom.list")"
          E_EXCL="$(list_entries_json "$FSR_PRESETS/exclude_clients.list")"
          printf '{"ok":true,"lists":{'
          first=1
          for n in telegram youtube iptv custom exclude_clients geo_exit; do
            [ "$first" = 1 ] || printf ','
            first=0
            c="$( [ ! -L "$FSR_PRESETS/$n.list" ] && cat "$FSR_PRESETS/$n.list" 2>/dev/null || echo '')"
            printf '"%s":%s' "$n" "$(printf '%s' "$c" | jq -Rs .)"
          done
          printf '},"entries":{"custom":%s,"exclude_clients":%s}}\n' "$E_CUSTOM" "$E_EXCL"
          ;;
      esac
    fi
    ;;
  ports_scan)
    _used="$( (netstat -tuln 2>/dev/null || ss -tuln 2>/dev/null || true) | awk '{print $4}' | awk -F':' '{print $NF}' | grep -E '^[0-9]+$' | sort -nu | tr '\n' ' ' )"
    find_free_port() {
      _p="$1"; _max="$2"
      while [ "$_p" -le "$_max" ]; do
        case " $_used " in
          *" $_p "*) _p=$((_p + 1)) ;;
          *) echo "$_p"; return 0 ;;
        esac
      done
      echo "$1"
    }
    _sug_fsr="$(find_free_port 8095 8130)"
    _sug_sd="$(find_free_port 5354 5390)"
    jq -cn --argjson fsr "${FSR_PORT:-8095}" --argjson sd "${SMARTDNS_PORT:-5354}" \
      --argjson s_fsr "$_sug_fsr" --argjson s_sd "$_sug_sd" \
      '{ok:true, fsr_port:$fsr, smartdns_port:$sd, suggest_fsr:$s_fsr, suggest_smartdns:$s_sd}'
    ;;
  set_port)
    BODY="$(read_post_body)"
    SVC="$(printf '%s' "$BODY" | jq -r '.service // ""' 2>/dev/null)"
    NP="$(printf '%s' "$BODY" | jq -r '.port // 0' 2>/dev/null | tr -cd '0-9')"
    if [ -z "$NP" ] || [ "$NP" -lt 1024 ] || [ "$NP" -gt 65535 ]; then
      printf '{"ok":false,"error":"Порт должен быть в диапазоне 1024–65535"}\n'
      exit 0
    fi
    _used="$( (netstat -tuln 2>/dev/null || ss -tuln 2>/dev/null || true) | awk '{print $4}' | awk -F':' '{print $NF}' | grep -E '^[0-9]+$' | sort -nu | tr '\n' ' ' )"
    case "$SVC" in
      fsr)
        if [ "$NP" != "${FSR_PORT:-8095}" ]; then
          case " $_used " in
            *" $NP "*) printf '{"ok":false,"error":"Порт %s уже занят на роутере"}\n' "$NP"; exit 0 ;;
          esac
        fi
        require_checkpoint_and_arm "Перед сменой порта FSR ($NP)"
        fsr_set_conf FSR_PORT "$NP" || config_error
        if [ "$FSR_PLATFORM" = openwrt ] && [ -f "$FSR_SHARE/luci.sha256" ]; then
          . "$FSR_SCRIPTS/luci.sh"
          fsr_luci_sync "$NP" || config_error
        fi
        LAN_IP="$(fsr_detect_lan_ip)"
        if [ "$FSR_PLATFORM" != openwrt ] && [ -f "$FSR_ETC/lighttpd.conf.template" ]; then
          _ltmp="$FSR_RUN/lighttpd.conf.tmp.$$"
          sed -e "s|__LAN_IP__|${LAN_IP}|g" -e "s|__FSR_PORT__|${NP}|g" \
            "$FSR_ETC/lighttpd.conf.template" > "$_ltmp" && \
            chmod 600 "$_ltmp" && mv "$_ltmp" "$FSR_ETC/lighttpd.conf" || config_error
        fi
        fsr_log "FSR_PORT changed -> $NP (restarting S96fsr)"
        run_locked_background restart_panel_later
        printf '{"ok":true,"service":"fsr","port":%s,"redirect_url":"http://%s:%s","armed":true,"arm_token":"%s"}\n' "$NP" "$LAN_IP" "$NP" "$_atok"
        ;;
      smartdns)
        if [ "$NP" = "5353" ]; then
          printf '{"ok":false,"error":"Порт 5353 зарезервирован системным avahi-daemon (mDNS)"}\n'
          exit 0
        fi
        if [ "$NP" != "${SMARTDNS_PORT:-5354}" ]; then
          case " $_used " in
            *" $NP "*) printf '{"ok":false,"error":"Порт %s уже занят на роутере"}\n' "$NP"; exit 0 ;;
          esac
        fi
        require_dns_port "$NP"
        require_checkpoint_and_arm "Перед сменой порта SmartDNS ($NP)"
        fsr_set_conf SMARTDNS_PORT "$NP" || config_error
        fsr_load_conf
        if ! "$FSR_SCRIPTS/smartdns-sync.sh" apply >/dev/null 2>&1; then
          printf '{"ok":false,"error":"Не удалось перезапустить SmartDNS на порту %s"}\n' "$NP"
          exit 0
        fi
        fsr_log "SMARTDNS_PORT changed -> $NP"
        printf '{"ok":true,"service":"smartdns","port":%s,"armed":true,"arm_token":"%s"}\n' "$NP" "$_atok"
        ;;
      *)
        printf '{"ok":false,"error":"Допустимо: fsr или smartdns"}\n'
        ;;
    esac
    ;;
  *)
    printf '{"ok":false,"error":"Unknown action"}\n'
    ;;
esac
