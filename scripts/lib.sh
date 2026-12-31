#!/bin/sh
# FSR common shell library (POSIX / BusyBox ash — hardened v0.3)
# POSIX sh has no portable way to discover a sourced file's path.
_fsr_lib="${FSR_LIB:-${SCRIPT_DIR:-./scripts}/lib.sh}"
. "${_fsr_lib%/*}/platform.sh"
fsr_platform_init
FSR_VERSION=0.7.8
FSR_GEO_TTL=60
FSR_WARP_DEFAULT_SNI=consumer-masque.cloudflareclient.com

fsr_ensure_run_dir() {
  [ ! -L "$FSR_RUN" ] || return 1
  if [ ! -d "$FSR_RUN" ]; then
    (umask 077 && mkdir -p "$FSR_RUN") || return 1
  fi
}

# Serialize CGI writes, network rollback and component installation.
# A running 0.3.1 updater may still hold its old lock during handover.
# Pass a per-operation receipt to synchronous route helpers. An old
# environment inherited by a daemon cannot bypass the next reservation.
fsr_lock_receipt() {
  FSR_LOCK_RECEIPT="$(mktemp "$1/owner.XXXXXX")" || return 1
  export FSR_LOCK_RECEIPT
}

fsr_update_lock() {
  [ ! -d "$FSR_RUN/updater.lock" ] &&
    (umask 077; mkdir "$FSR_RUN/update.lock" 2>/dev/null) || return 1
  fsr_lock_receipt "$FSR_RUN/update.lock" || {
    rmdir "$FSR_RUN/update.lock" 2>/dev/null || true
    return 1
  }
}

fsr_in_operation() {
  case "${FSR_LOCK_RECEIPT:-}" in
    "$FSR_RUN/update.lock"/owner.??????|"$FSR_RUN/updater.lock"/owner.??????)
      [ -f "$FSR_LOCK_RECEIPT" ] && [ ! -L "$FSR_LOCK_RECEIPT" ] ;;
    *) return 1 ;;
  esac
}

fsr_update_unlock() {
  if fsr_in_operation; then
    rm -f "$FSR_LOCK_RECEIPT" && rmdir "$FSR_RUN/update.lock" 2>/dev/null || true
  fi
  unset FSR_LOCK_RECEIPT
}

# An external D2K update can outlive the process that requested it.
fsr_d2k_busy() {
  [ -f /opt/d2k/state/update.json ] && [ -r /opt/d2k/state/update.json ] &&
    jq -e '.busy=="installing"' /opt/d2k/state/update.json >/dev/null 2>&1
}
# Always acquire a fresh reservation at an entry point. Only synchronous
# helpers may join the caller's already active reservation.
fsr_begin_operation() {
  fsr_ensure_run_dir && fsr_update_lock || return 1
  trap 'fsr_update_unlock' 0
  trap 'exit 1' HUP INT TERM
  if fsr_d2k_busy; then
    trap - 0 HUP INT TERM
    fsr_update_unlock
    return 1
  fi
  return 0
}

# Prepare privately, then commit by renaming a sibling. /tmp and /opt need
# not share a filesystem, so a direct mv from FSR_RUN can copy and truncate.
fsr_restore_file() (
  umask 077
  [ -f "$1" ] && [ ! -L "$1" ] && [ ! -d "$2" ] || exit 1
  fsr_ensure_run_dir || exit 1
  _tmp="$(mktemp "$FSR_RUN/restore.XXXXXX")" || exit 1
  _stage=""
  trap 'rm -f "$_tmp"; [ -z "$_stage" ] || rm -f "$_stage"' 0
  trap 'exit 1' HUP INT TERM
  cp -p "$1" "$_tmp" || exit 1
  if [ -n "${3:-}" ]; then chmod "$3" "$_tmp" || exit 1; fi
  _stage="$(mktemp "$2.fsr.XXXXXX")" || exit 1
  mv -f "$_tmp" "$_stage" && mv -f "$_stage" "$2"
)

# Only the public web tree is readable. Never recursively chmod FSR_SHARE.
fsr_panel_permissions() (
  for _dir in "$1" "$1/cgi-bin"; do
    [ -d "$_dir" ] && [ ! -L "$_dir" ] || exit 1
  done
  [ -f "$1/cgi-bin/api.cgi" ] && [ ! -L "$1/cgi-bin/api.cgi" ] || exit 1
  chmod 755 "$1" "$1/cgi-bin" "$1/cgi-bin/api.cgi" || exit 1
  for _file in index.html assets.js i18n.js manifest.json favicon.svg; do
    [ -f "$1/$_file" ] && [ ! -L "$1/$_file" ] && chmod 644 "$1/$_file" || exit 1
  done
)

fsr_sanitize_conf_val() {
  # Strict allowlist of safe config characters (no spaces, quotes, shell metachars)
  printf '%s' "$1" | tr -dc 'A-Za-z0-9._:/-'
}

fsr_valid_conf_key() {
  case "$1" in
    FSR_PORT|PROFILE|LAN_IFACE|LAN_SUBNET|ROUTE_TABLE|USQUE_IFACE|TG_BACKEND|\
    MOD_TELEGRAM|MOD_YOUTUBE_IPTV|MOD_D2K|MOD_SMARTDNS|SMARTDNS_MODE|\
    EXTERNAL_DNS_IP|SMARTDNS_AI_ENABLED|SMARTDNS_AI_PROVIDER|SMARTDNS_DOH_ENABLED|\
    SMARTDNS_GAMING_ENABLED|SMARTDNS_PORT|FSR_LOG_VERBOSE|WARP_AUTO_FAILOVER|\
    WARP_WATCHDOG|USQUE_TRANSPORT|USQUE_ENDPOINT|USQUE_PORT|USQUE_SNI|\
    WARP_EXIT_MODE|WARP_EXIT_COUNTRY|WARP_EXIT_FALLBACK|\
    WARP_DONOR_SOCKS|OPERA_AUTO_FALLBACK|GOMEMLIMIT_MB|OPERA_ENABLED|OPERA_REGION|OPERA_SCOPE|OPERA_VIA_WARP)
      return 0 ;;
    *)
      return 1 ;;
  esac
}

# Only this fixed Cloudflare pool is eligible for an automatic override.
fsr_warp_ip() {
  case "$1" in
    162.159.198.[12]|162.159.199.[12]|162.159.197.[12]|162.159.195.1|162.159.193.1|162.159.192.1) return 0 ;;
    *) return 1 ;;
  esac
}

fsr_warp_pair() {
  fsr_warp_ip "$1" || return 1
  case "$2" in 443|8443|4443|500|1701|4500) return 0 ;; *) return 1 ;; esac
}

# Only DNS names are suitable for TLS SNI. Empty is a separate "reset" action.
fsr_valid_sni() {
  [ "${#1}" -le 253 ] || return 1
  case "$1" in
    ''|*[!abcdefghijklmnopqrstuvwxyz0123456789.-]*) return 1 ;;
    *.*) ;;
    *) return 1 ;;
  esac
  _sni_rest="$1"
  while :; do
    _sni_label="${_sni_rest%%.*}"
    case "$_sni_label" in ''|-*|*-) return 1 ;; esac
    [ "${#_sni_label}" -le 63 ] || return 1
    [ "$_sni_rest" != "$_sni_label" ] || break
    _sni_rest="${_sni_rest#*.}"
  done
  # An IP literal would change how curl interprets the URL and --resolve.
  case "$_sni_label" in xn--?*) ;; *[!abcdefghijklmnopqrstuvwxyz]*) return 1 ;; esac
}

# Leave -s absent for the built-in default. Only accept one complete line
# from the watchdog, including files without a final newline.
fsr_warp_sni() {
  WARP_SNI="$USQUE_SNI"
  if [ -n "$WARP_SNI" ]; then fsr_valid_sni "$WARP_SNI"; return; fi
  _sni_file="$FSR_RUN/usque-sni"
  [ -f "$_sni_file" ] && [ ! -L "$_sni_file" ] || return 0
  _sni_size="$(wc -c < "$_sni_file")" || return 1
  [ "$_sni_size" -le 254 ] || return 0
  _sni_line=""
  if IFS= read -r _sni_line < "$_sni_file"; then _sni_size=$((_sni_size - 1)); fi
  if [ "$_sni_size" -eq "${#_sni_line}" ] && fsr_valid_sni "$_sni_line"; then
    WARP_SNI="$_sni_line"
  fi
}

fsr_valid_port() {
  case "$1" in ''|0*|*[!0-9]*) return 1 ;; esac
  [ "${#1}" -le 5 ] && [ "$1" -le 65535 ]
}

fsr_valid_donor() {
  case "$1" in ''|*[!0-9.:]*|*:*:*|0.*|255.*) return 1 ;; *:*) ;; *) return 1 ;; esac
  fsr_valid_port "${1##*:}" || return 1
  printf '%s\n' "${1%:*}" | awk -F . '
    NF!=4 || $1>=224 {exit 1}
    {for(i=1;i<=4;i++) if ($i !~ /^(0|[1-9][0-9]*)$/ || length($i)>3 || $i>255) exit 1}'
}

fsr_load_conf() {
  # Safe defaults
  FSR_CONF_LOADED=0
  FSR_PORT="8095"
  PROFILE="auto"
  LAN_IFACE="$FSR_LAN_DEFAULT"
  LAN_SUBNET="192.168.1.0/24"
  ROUTE_TABLE="199"
  USQUE_IFACE="usque0"
  TG_BACKEND="usque"
  MOD_TELEGRAM="1"
  MOD_YOUTUBE_IPTV="1"
  MOD_D2K="1"
  MOD_SMARTDNS="0"
  SMARTDNS_MODE="standby"
  EXTERNAL_DNS_IP=""
  SMARTDNS_AI_ENABLED="1"
  SMARTDNS_AI_PROVIDER="comss"
  SMARTDNS_DOH_ENABLED="0"
  SMARTDNS_GAMING_ENABLED="0"
  SMARTDNS_PORT="5354"
  FSR_LOG_VERBOSE="0"
  WARP_AUTO_FAILOVER="0"
  OPERA_ENABLED=0
  OPERA_REGION=EU
  OPERA_AUTO_FALLBACK=0
  OPERA_SCOPE=geo
  OPERA_VIA_WARP=1
  USQUE_ENDPOINT=""
  USQUE_PORT=""
  USQUE_SNI=""
  WARP_EXIT_MODE=auto
  WARP_EXIT_COUNTRY=""
  WARP_EXIT_FALLBACK=usque
  WARP_DONOR_SOCKS=""
  WARP_WATCHDOG="1"
  USQUE_TRANSPORT="auto"
  GOMEMLIMIT_MB="16"

  # Safe line-by-line parser with strict allowlist (NEVER dot-source untrusted conf!)
  [ -r "$FSR_CONF" ] || return 0
  while IFS= read -r _line || [ -n "$_line" ]; do
    # The two-second DNS check needs only the mode, socket and interfaces.
    # Skip unrelated settings before running any external parser.
    if [ "${1:-}" = dns-watch ]; then
      case "$_line" in
        *LAN_IFACE*|*USQUE_IFACE*|*MOD_SMARTDNS*|*SMARTDNS_MODE*|*SMARTDNS_PORT*) ;;
        *) continue ;;
      esac
    fi
    _line="$(printf '%s' "$_line" | tr -d '\r')"
    case "$_line" in
      ''|'#'*|*'='*) ;;
      *) continue ;;
    esac
    case "$_line" in
      ''|'#'*) continue ;;
    esac
    _k="${_line%%=*}"
    _v="${_line#*=}"
    _k="$(printf '%s' "$_k" | tr -d ' \t')"
    # Strip inline comments (# ...) and surrounding whitespace BEFORE quote stripping
    _v="${_v%%#*}"
    _v="$(printf '%s' "$_v" | sed 's/^[ \t]*//;s/[ \t]*$//')"
    # Strip surrounding matching double/single quotes if present
    case "$_v" in
      \"*\") _v="${_v#\"}"; _v="${_v%\"}" ;;
      \'*\') _v="${_v#\'}"; _v="${_v%\'}" ;;
    esac
    case "$_k" in
      WARP_EXIT_MODE|WARP_EXIT_COUNTRY|WARP_EXIT_FALLBACK|\
      USQUE_ENDPOINT|USQUE_PORT|USQUE_SNI|OPERA_AUTO_FALLBACK|OPERA_SCOPE|OPERA_VIA_WARP|WARP_DONOR_SOCKS)
        case "$_v" in *[!A-Za-z0-9.:_-]*) continue ;; esac ;;
    esac
    _v="$(fsr_sanitize_conf_val "$_v")"
    fsr_valid_conf_key "$_k" || continue
    FSR_CONF_LOADED=1
    case "$_k" in
      FSR_PORT)                FSR_PORT="$_v" ;;
      PROFILE)                 PROFILE="$_v" ;;
      LAN_IFACE)               LAN_IFACE="$_v" ;;
      LAN_SUBNET)              LAN_SUBNET="$_v" ;;
      ROUTE_TABLE)             ROUTE_TABLE="$_v" ;;
      USQUE_IFACE)             USQUE_IFACE="$_v" ;;
      TG_BACKEND)              TG_BACKEND="$_v" ;;
      MOD_TELEGRAM)            MOD_TELEGRAM="$_v" ;;
      MOD_YOUTUBE_IPTV)        MOD_YOUTUBE_IPTV="$_v" ;;
      MOD_D2K)                 MOD_D2K="$_v" ;;
      MOD_SMARTDNS)            MOD_SMARTDNS="$_v" ;;
      SMARTDNS_MODE)           SMARTDNS_MODE="$_v" ;;
      EXTERNAL_DNS_IP)         EXTERNAL_DNS_IP="$_v" ;;
      SMARTDNS_AI_ENABLED)     SMARTDNS_AI_ENABLED="$_v" ;;
      SMARTDNS_AI_PROVIDER)    SMARTDNS_AI_PROVIDER="$_v" ;;
      SMARTDNS_DOH_ENABLED)    SMARTDNS_DOH_ENABLED="$_v" ;;
      SMARTDNS_GAMING_ENABLED) SMARTDNS_GAMING_ENABLED="$_v" ;;
      SMARTDNS_PORT)           SMARTDNS_PORT="$_v" ;;
      FSR_LOG_VERBOSE)         FSR_LOG_VERBOSE="$_v" ;;
      WARP_AUTO_FAILOVER)      WARP_AUTO_FAILOVER="$_v" ;;
      OPERA_SCOPE)             case "$_v" in geo|all) OPERA_SCOPE="$_v" ;; esac ;;
      OPERA_VIA_WARP)          case "$_v" in 0|1) OPERA_VIA_WARP="$_v" ;; esac ;;
      OPERA_ENABLED)           case "$_v" in 0|1) OPERA_ENABLED="$_v" ;; esac ;;
      OPERA_REGION)            case "$_v" in EU|AM|AS) OPERA_REGION="$_v" ;; esac ;;
      WARP_WATCHDOG)           WARP_WATCHDOG="$_v" ;;
      USQUE_TRANSPORT)         case "$_v" in h3|h2|auto|awg) USQUE_TRANSPORT="$_v" ;; esac ;;
      USQUE_ENDPOINT)          if fsr_warp_ip "$_v"; then USQUE_ENDPOINT="$_v"; fi ;;
      USQUE_PORT)              if fsr_valid_port "$_v"; then USQUE_PORT="$_v"; fi ;;
      USQUE_SNI)
        case "$_v" in *[A-Z]*) _v="$(printf '%s' "$_v" | tr 'A-Z' 'a-z')" ;; esac
        if [ -z "$_v" ] || fsr_valid_sni "$_v"; then USQUE_SNI="$_v"; fi ;;
      OPERA_AUTO_FALLBACK)     case "$_v" in 0|1) OPERA_AUTO_FALLBACK="$_v" ;; esac ;;
      WARP_DONOR_SOCKS)        if fsr_valid_donor "$_v"; then WARP_DONOR_SOCKS="$_v"; fi ;;
      WARP_EXIT_MODE)          case "$_v" in auto|vpngate|wg|socks5) WARP_EXIT_MODE="$_v" ;; esac ;;
      WARP_EXIT_COUNTRY)       case "$_v" in [A-Z][A-Z]|'') WARP_EXIT_COUNTRY="$_v" ;; esac ;;
      WARP_EXIT_FALLBACK)      case "$_v" in usque|opera) WARP_EXIT_FALLBACK="$_v" ;; esac ;;
      GOMEMLIMIT_MB)           GOMEMLIMIT_MB="$_v" ;;
    esac
  done < "$FSR_CONF"
}

fsr_set_conf() (
  key="$1"
  fsr_valid_conf_key "$key" || exit 1
  if [ "$key" = USQUE_SNI ] && [ -n "$2" ]; then fsr_valid_sni "$2" || exit 1; fi
  case "$key" in
    OPERA_SCOPE) case "$2" in geo|all) ;; *) exit 1 ;; esac ;;
    OPERA_VIA_WARP) case "$2" in 0|1) ;; *) exit 1 ;; esac ;;
    WARP_EXIT_MODE) case "$2" in auto|vpngate|wg|socks5) ;; *) exit 1 ;; esac ;;
    WARP_EXIT_COUNTRY) case "$2" in [A-Z][A-Z]|'') ;; *) exit 1 ;; esac ;;
    WARP_EXIT_FALLBACK) case "$2" in usque|opera) ;; *) exit 1 ;; esac ;;
  esac
  val="$(fsr_sanitize_conf_val "$2")" || exit 1
  umask 077
  mkdir -p "${FSR_CONF%/*}" || exit 1
  [ ! -L "$FSR_CONF" ] && { [ ! -e "$FSR_CONF" ] || [ -f "$FSR_CONF" ]; } || exit 1
  tmp="$(mktemp "$FSR_CONF.tmp.XXXXXX")" || exit 1
  trap 'rm -f "$tmp"' 0
  trap 'exit 1' HUP INT TERM
  if [ -f "$FSR_CONF" ]; then
    awk -v k="$key" -v v="$val" '
      BEGIN { found = 0 }
      { name=$0; sub(/=.*/, "", name); gsub(/[ \t]/, "", name) }
      name==k && index($0,"=") { if (!found) print k "=\"" v "\""; found = 1; next }
      { print }
      END { if (!found) print k "=\"" v "\"" }
    ' "$FSR_CONF" > "$tmp" || exit 1
  else
    printf '%s="%s"\n' "$key" "$val" > "$tmp" || exit 1
  fi
  [ -s "$tmp" ] && chmod 600 "$tmp" && mv -f "$tmp" "$FSR_CONF"
)

fsr_log() {
  msg="$1"
  fsr_ensure_run_dir
  ts="$(date '+%H:%M:%S' 2>/dev/null || echo '00:00:00')"
  line="$ts [fsr] $msg"
  printf '%s\n' "$line" >> "$FSR_LOG"
  # Atomic directory lock to avoid concurrent rotation race
  _lk="$FSR_RUN/log.lock"
  if mkdir "$_lk" 2>/dev/null; then
    if [ -f "$FSR_LOG" ]; then
      cnt="$(wc -l < "$FSR_LOG" 2>/dev/null || echo 0)"
      if [ "$cnt" -gt 220 ]; then
        tail -n 200 "$FSR_LOG" > "$FSR_RUN/fsr.log.tmp.$$" && mv "$FSR_RUN/fsr.log.tmp.$$" "$FSR_LOG"
      fi
    fi
    rmdir "$_lk" 2>/dev/null || true
  fi
}

# Use the same UDP capability test in the read-only inventory and probe.
fsr_probe_udp_tool() {
  if command -v nc >/dev/null 2>&1 && nc -h 2>&1 | grep -Eq '(^|[[:space:]]|\[)-[a-zA-Z0-9]*u'; then
    echo nc
  elif command -v socat >/dev/null 2>&1; then
    echo socat
  else
    return 1
  fi
}

fsr_detect_arch() {
  if command -v "$FSR_PKG_MGR" >/dev/null 2>&1; then
    if [ "$FSR_PKG_MGR" = apk ]; then
      _oa="$(apk --print-arch 2>/dev/null)" || _oa=""
    else
      _oa="$(opkg print-architecture 2>/dev/null | awk '{print $2}' | tr '\n' ' ')"
    fi
    case "$_oa" in
      *aarch64*|*arm64*) echo "arm64"; return ;;
      *armv7*|*arm_cortex-a*)   echo "armv7"; return ;;
      *armv6*)   echo "armv6"; return ;;
      *armv5*)   echo "armv5"; return ;;
      *mips64el*) echo "mips64le"; return ;;
      *mipsel*|*mipsle*)  echo "mipsle"; return ;;
      *mips-*|*mips_*|mips|"mips "*)   echo "mips"; return ;;
      *x86_64*|*x64*) echo "amd64"; return ;;
    esac
  fi
  u="$(uname -m 2>/dev/null || echo unknown)"
  case "$u" in
    aarch64|arm64) echo "arm64" ;;
    armv7*) echo "armv7" ;;
    armv6*) echo "armv6" ;;
    armv5*) echo "armv5" ;;
    mips64el) echo "mips64le" ;;
    mips64) echo "mips64" ;;
    mipsel|mipsle) echo "mipsle" ;;
    mips*) echo "mips" ;;
    x86_64) echo "amd64" ;;
    *) echo "$u" ;;
  esac
}

fsr_detect_ram_mb() {
  awk '/^MemTotal:/ { printf "%d\n", int($2 / 1024); exit }' /proc/meminfo 2>/dev/null || echo 0
}

fsr_detect_profile() {
  ram="$(fsr_detect_ram_mb)"
  if [ "$ram" -lt 190 ] 2>/dev/null; then
    echo "lite"
  elif [ "$ram" -le 450 ] 2>/dev/null; then
    echo "standard"
  else
    echo "full"
  fi
}

fsr_profile_gomemlimit() {
  case "$1" in
    lite) echo 12 ;;
    standard) echo 16 ;;
    *) echo 24 ;;
  esac
}

fsr_detect_model() {
  if [ "$FSR_PLATFORM" != openwrt ] && command -v ndmc >/dev/null 2>&1; then
    m="$(ndmc -c 'show version' 2>/dev/null | awk -F': ' '/^ *model:/ {print $2; exit}' | tr -d '\r')"
    [ -n "$m" ] && { echo "$m"; return; }
  fi
  if [ -f /proc/device-tree/model ]; then
    m="$(tr -d '\0\r\n' < /proc/device-tree/model 2>/dev/null)"
    [ -n "$m" ] && { echo "$m"; return; }
  fi
  if [ -f /proc/cpuinfo ]; then
    m="$(awk -F': ' '/^(model name|Hardware|system type|machine)/ {print $2; exit}' /proc/cpuinfo | tr -d '\r')"
    [ -n "$m" ] && { echo "$m"; return; }
  fi
  if [ "$FSR_PLATFORM" = openwrt ]; then echo OpenWrt; else echo "Keenetic / Netcraze"; fi
}

fsr_read_temp_c() {
  best=0
  for f in /sys/class/thermal/thermal_zone*/temp; do
    [ -r "$f" ] || continue
    v="$(cat "$f" 2>/dev/null || echo 0)"
    case "$v" in ''|*[!0-9-]*) continue ;; esac
    if [ "$v" -gt 1000 ]; then
      v="$((v / 1000))"
    fi
    if [ "$v" -gt "$best" ] && [ "$v" -lt 150 ]; then
      best="$v"
    fi
  done
  echo "$best"
}

fsr_read_disk_temp_c() {
  best=0
  for f in /sys/class/nvme/*/hwmon*/temp*_input /sys/class/block/*/device/hwmon*/temp*_input; do
    [ -r "$f" ] || continue
    v="$(cat "$f" 2>/dev/null || echo 0)"
    case "$v" in ''|*[!0-9-]*) continue ;; esac
    [ "$v" -gt 1000 ] && v="$((v / 1000))"
    if [ "$v" -gt "$best" ] && [ "$v" -lt 130 ]; then
      best="$v"
    fi
  done
  if [ "$best" -eq 0 ]; then
    for h in /sys/class/hwmon/hwmon*; do
      [ -r "$h/name" ] || continue
      nm="$(cat "$h/name" 2>/dev/null | tr 'A-Z' 'a-z')"
      case "$nm" in
        *nvme*|*drivetemp*|*sata*|*ssd*)
          if [ -r "$h/temp1_input" ]; then
            v="$(cat "$h/temp1_input" 2>/dev/null || echo 0)"
            case "$v" in ''|*[!0-9-]*) continue ;; esac
            [ "$v" -gt 1000 ] && v="$((v / 1000))"
            [ "$v" -gt "$best" ] && [ "$v" -lt 130 ] && best="$v"
          fi
          ;;
      esac
    done
  fi
  if [ "$best" -eq 0 ] && command -v smartctl >/dev/null 2>&1; then
    for dev in /dev/nvme0 /dev/sda; do
      [ -e "$dev" ] || continue
      v="$(smartctl -A "$dev" 2>/dev/null | awk '/Temperature:/ {print $2; exit} /Temperature_Celsius/ {print $10; exit}')"
      case "$v" in ''|*[!0-9]*) continue ;; esac
      [ "$v" -gt "$best" ] && [ "$v" -lt 130 ] && best="$v"
    done
  fi
  echo "$best"
}

fsr_clean_list() {
  file="$1"
  [ -f "$file" ] || return 0
  awk '{
    sub(/#.*/, "");
    gsub(/[ \t\r]+/, "");
    if (length($0) > 0) print $0;
  }' "$file"
}

# A plain list of host names, never shell input or an IP prefix supplied
# by a browser. Reject malformed files as a whole, including embedded spaces.
fsr_geo_domains() (
  _list="${1:-$FSR_PRESETS/geo_exit.list}"
  [ ! -L "$_list" ] || exit 1
  [ -e "$_list" ] || exit 0
  [ -f "$_list" ] && [ -r "$_list" ] || exit 1
  fsr_geo_filter < "$_list"
)

fsr_geo_filter() {
  LC_ALL=C awk '
    {sub(/#.*/, ""); sub(/^[ \t]+/, ""); sub(/[ \t\r]+$/, ""); host=tolower($0)}
    !length(host) || seen[host]++ {next}
    {
      n=split(host, labels, ".")
      if (++count>32 || n<2 || length(host)>253 || labels[n]!~/^([a-z][a-z]+|xn--[a-z0-9-]+)$/) exit 1
      for (i=1; i<=n; i++) {
        if (length(labels[i])>63 || labels[i]!~/^[a-z0-9-]+$/ || labels[i]~/^-|-$/) exit 1
      }
      print host
    }'
}

# A snapshot is published only after every present file has been copied.
# Recompute the inventory locally instead of following paths in a manifest.
fsr_snapshot_manifest() (
  cd "$1" || exit 1
  set +f
  LC_ALL=C; export LC_ALL
  for _file in fsr.conf presets/*.list fsr-smartdns.conf lighttpd.conf S97usque \
      warp-exit.files warp-donor.wg warp-donor.env \
      usque/config.json usque/awg.json usque/routes.sh usque/on-connect.sh usque/on-disconnect.sh \
      takeover/on-connect.sh takeover/on-disconnect.sh takeover/adopt takeover/usque.owned; do
    [ ! -L "$_file" ] || exit 1
    [ -e "$_file" ] || continue
    [ -f "$_file" ] && sha256sum "$_file" || exit 1
  done
)

fsr_snapshot_valid() (
  [ -d "$1" ] && [ ! -L "$1" ] && [ -f "$1/fsr.conf" ] && [ -s "$1/fsr.conf" ] || exit 1
  for _part in fsr.conf presets usque takeover meta.txt manifest; do
    [ ! -L "$1/$_part" ] || exit 1
  done
  FSR_CONF="$1/fsr.conf"
  fsr_load_conf || exit 1
  [ "$FSR_CONF_LOADED" = 1 ] || exit 1
  case "$ROUTE_TABLE" in 19[0-9]) ;; *) exit 1 ;; esac
  case "$FSR_PORT" in ''|*[!0-9]*) exit 1 ;; esac
  [ "$FSR_PORT" -gt 0 ] && [ "$FSR_PORT" -le 65535 ] &&
    fsr_valid_ifname "$LAN_IFACE" && fsr_valid_ifname "$USQUE_IFACE" || exit 1
  for _part in presets usque takeover; do
    [ ! -e "$1/$_part" ] || [ -d "$1/$_part" ] || exit 1
  done
  # geo_exit.list is part of the sealed presets set, including an empty list.
  if [ -e "$1/presets/geo_exit.list" ]; then
    fsr_geo_domains "$1/presets/geo_exit.list" >/dev/null || exit 1
  fi
  # Validate even legacy files before replacing any live settings.
  _actual="$(fsr_snapshot_manifest "$1")" || exit 1
  if [ -e "$1/manifest" ] || grep -qx 'FORMAT=2' "$1/meta.txt" 2>/dev/null; then
    [ -d "$1/presets" ] && [ -f "$1/manifest" ] && [ -s "$1/manifest" ] && [ -f "$1/meta.txt" ] || exit 1
    [ "$_actual" = "$(cat "$1/manifest")" ] || exit 1
  fi
)

fsr_backup_file() {
  [ ! -L "$1" ] || return 1
  [ -e "$1" ] || return 0
  [ -f "$1" ] && cp -f "$1" "$2" && chmod "$3" "$2"
}

fsr_backup_create() (
  umask 077
  set +f
  label="${1:-$(date '+%Y%m%d-%H%M%S')-$$}"
  reason="${2:-Ручной бэкап}"
  case "$label" in ''|latest|*[!A-Za-z0-9_-]*) exit 1 ;; esac
  dest="$FSR_BACKUP/$label"
  [ -s "$FSR_CONF" ] && [ -f "$FSR_CONF" ] && [ ! -L "$FSR_CONF" ] &&
    [ ! -L "$FSR_BACKUP" ] && [ ! -e "$dest" ] && [ ! -L "$dest" ] &&
    [ ! -d "$FSR_BACKUP/latest.path" ] || exit 1
  mkdir -p "$FSR_BACKUP" && chmod 700 "$FSR_BACKUP" || exit 1
  stage="$(mktemp -d "$FSR_BACKUP/.snapshot.XXXXXX")" || exit 1
  trap 'rm -rf "$stage"' 0
  trap 'exit 1' HUP INT TERM
  mkdir "$stage/presets" || exit 1
  fsr_backup_file "$FSR_CONF" "$stage/fsr.conf" 600 || exit 1
  # A sealed marker distinguishes "no saved donor" from older snapshots.
  printf '1\n' > "$stage/warp-exit.files" || exit 1
  for _name in warp-donor.wg warp-donor.env; do
    fsr_backup_file "$FSR_ETC/$_name" "$stage/$_name" 600 || exit 1
  done
  [ ! -L "$FSR_PRESETS" ] || exit 1
  if [ -e "$FSR_PRESETS" ]; then
    [ -d "$FSR_PRESETS" ] && [ -r "$FSR_PRESETS" ] && [ -x "$FSR_PRESETS" ] || exit 1
    for _pf in "$FSR_PRESETS"/*.list; do
      fsr_backup_file "$_pf" "$stage/presets/${_pf##*/}" 600 || exit 1
    done
  fi
  if [ "${3:-}" = takeover ]; then
    # Keep external hooks separate. A routine network rollback must never
    # put an old, unowned executable into the new managed tunnel.
    [ "$FSR_PLATFORM" = keenetic_entware ] && mkdir "$stage/takeover" || exit 1
    for _src in /opt/etc/init.d/S97usque "$FSR_USQUE_DIR/on-connect.sh" "$FSR_USQUE_DIR/on-disconnect.sh" \
        "$FSR_ETC/adopt" "$FSR_ETC/usque.owned"; do
      [ ! -L "$_src" ] || exit 1
      [ -e "$_src" ] || continue
      _saved="$stage/takeover/${_src##*/}"
      if [ "$_src" = /opt/etc/init.d/S97usque ]; then _saved="$stage/S97usque"; fi
      [ -f "$_src" ] && cp -p "$_src" "$_saved" || exit 1
    done
    [ -s "$stage/S97usque" ] || exit 1
  elif fsr_usque_owned; then
    mkdir "$stage/usque" || exit 1
    for _name in config.json awg.json routes.sh on-connect.sh on-disconnect.sh; do
      fsr_backup_file "$FSR_USQUE_DIR/$_name" "$stage/usque/$_name" 600 || exit 1
    done
    if [ "$FSR_PLATFORM" = keenetic_entware ]; then
      fsr_backup_file /opt/etc/init.d/S97usque "$stage/S97usque" 700 || exit 1
    fi
  fi
  fsr_backup_file "$FSR_ETC/smartdns.conf" "$stage/fsr-smartdns.conf" 600 || exit 1
  if [ "$FSR_PLATFORM" = keenetic_entware ]; then
    fsr_backup_file "$FSR_ETC/lighttpd.conf" "$stage/lighttpd.conf" 600 || exit 1
  fi
  printf 'FORMAT=2\nTS=%s\nLABEL=%s\nREASON=%s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$label" "$reason" > "$stage/meta.txt" || exit 1
  fsr_snapshot_manifest "$stage" > "$stage/manifest" && fsr_snapshot_valid "$stage" || exit 1
  printf '%s\n' "$dest" > "$stage/latest.path" || exit 1
  mv "$stage" "$dest" || exit 1
  if ! mv -f "$dest/latest.path" "$FSR_BACKUP/latest.path"; then
    rm -rf "$dest"
    exit 1
  fi
  _arm_keep=""
  [ -f "$FSR_RUN/arm.state" ] && _arm_keep="$(awk '{print $2}' "$FSR_RUN/arm.state" 2>/dev/null || echo '')"
  _cnt=0
  for _d in $(ls -1dt "$FSR_BACKUP"/auto-* 2>/dev/null); do
    _cnt=$((_cnt + 1))
    if [ "$_cnt" -gt 8 ]; then
      [ -n "$_arm_keep" ] && [ "$(basename "$_d")" = "$_arm_keep" ] && continue
      rm -rf "$_d" 2>/dev/null || true
    fi
  done
  fsr_log "backup created: $label ($reason)"
  printf '%s\n' "$dest"
)

# Manual callers need a usable, published path even when an I/O error
# happens while writing the very last file of the snapshot.
fsr_checkpoint() (
  _path="$(fsr_backup_create "" "Ручной бэкап")" || exit 1
  [ -n "$_path" ] && [ -s "$_path/fsr.conf" ] && [ -s "$_path/manifest" ] || exit 1
  printf '%s\n' "$_path"
)

fsr_auto_checkpoint() {
  reason="${1:-Авто-точка}"
  _base="auto-$(date '+%Y%m%d-%H%M%S')-$$"
  lbl="$_base"
  _seq=1
  while [ -d "$FSR_BACKUP/$lbl" ]; do
    lbl="${_base}-${_seq}"
    _seq=$((_seq + 1))
  done
  if fsr_backup_create "$lbl" "$reason" >/dev/null 2>&1 && [ -f "$FSR_BACKUP/$lbl/meta.txt" ]; then
    echo "$lbl"
    return 0
  fi
  return 1
}

fsr_smartdns_port() {
  if fsr_valid_port "${SMARTDNS_PORT:-}" && [ "$SMARTDNS_PORT" != 53 ] && [ "$SMARTDNS_PORT" != 5353 ]; then
    printf '%s\n' "$SMARTDNS_PORT"
  else echo 5354; fi
}

# Always bound DNS on minimal Entware images, too. Both PIDs below are
# direct children of this subshell, never values read from a PID file.
fsr_dns_watch() (
  umask 077
  reply="$(mktemp "$FSR_RUN/dns.XXXXXX")" || exit 1
  trap 'rm -f "$reply"' 0
  # Background commands otherwise inherit /dev/null on ash and dash.
  exec 8<&0
  "$@" <&8 > "$reply" &
  resolver=$!
  (
    sleep 3 &
    timer=$!
    trap 'kill "$timer" 2>/dev/null || :; exit 0' TERM
    if wait "$timer"; then kill -KILL "$resolver" 2>/dev/null || :; fi
  ) </dev/null >/dev/null 2>&1 &
  guard=$!
  trap 'kill "$resolver" "$guard" 2>/dev/null || :; exit 1' HUP INT TERM
  rc=0
  wait "$resolver" 2>/dev/null || rc=$?
  kill "$guard" 2>/dev/null || :
  wait "$guard" 2>/dev/null || :
  [ "$rc" = 0 ] && cat "$reply"
)

# Smart download for large release archives: no hard --max-time, so a
# slow link finishes, while a stall is cut after 30 s below 1 KiB/s.
fsr_curl() {
  if [ -t 1 ]; then
    curl -q -fL -# --proto '=https' --proto-redir '=https' \
      --connect-timeout 15 --speed-time 30 --speed-limit 1024 --retry 2 "$@"
  else
    curl -q -fsSL --proto '=https' --proto-redir '=https' \
      --connect-timeout 15 --speed-time 30 --speed-limit 1024 --retry 2 "$@"
  fi
}

# Verify real HTTPS egress through opera0 (catches silent TUN/proxy stalls).
fsr_opera_egress_ok() {
  _oc="$(curl -q --noproxy '*' --interface opera0 -s -o /dev/null -w '%{http_code}' \
    --proto '=https' -m 5 https://www.gstatic.com/generate_204 2>/dev/null)" || _oc=000
  [ "$_oc" = 204 ] && return 0
  _oc="$(curl -q --noproxy '*' --interface opera0 -s -o /dev/null -w '%{http_code}' \
    --proto '=https' -m 5 https://cp.cloudflare.com/generate_204 2>/dev/null)" || _oc=000
  [ "$_oc" = 204 ]
}

fsr_dns_run() {
  if command -v timeout >/dev/null 2>&1; then timeout 3 "$@"
  elif busybox timeout 1 true >/dev/null 2>&1; then busybox timeout 3 "$@"
  else fsr_dns_watch "$@"; fi
}

# Some Entware nslookup builds accept only port 53. Send one length-prefixed
# DNS question to the private TCP listener. Keep NUL bytes out of shell vars.
# Args: server port domain. Prints A records, one per line.
fsr_dns_tcp_query() (
  _srv="$1"; _port="$2"; _dom="$3"
  case "$_dom" in ''|*[!a-zA-Z0-9.-]*|.*|.*.) exit 1 ;; esac
  if command -v socat >/dev/null 2>&1; then
    set -- socat -t 2 -T 2 - "TCP4:$_srv:$_port,connect-timeout=1"
  elif command -v nc >/dev/null 2>&1; then
    if nc -h </dev/null 2>&1 | grep -Fq -- '--close'; then
      set -- nc -c "$_srv" "$_port"
    else
      set -- nc "$_srv" "$_port"
    fi
  else
    set -- busybox nc "$_srv" "$_port"
  fi
  umask 077
  reply="$(mktemp "$FSR_RUN/answer.XXXXXX")" || exit 1
  trap 'rm -f "$reply"' 0
  # Minimal BusyBox nc closes both directions on stdin EOF, even before
  # the first reply; GNU nc needs -c to close on stdin EOF instead of
  # waiting for SmartDNS's idle TCP keepalive. Hold stdin open for 2s.
  {
    # ID "FS", recursion desired, one question, IN A.
    # Pass NUL bytes as numeric %c args: BusyBox awk truncates format strings at \000.
    awk -v d="$_dom" 'BEGIN {
      n=split(d, p, ".")
      wire=1
      for (i=1; i<=n; i++) wire+=1+length(p[i])
      len=12+wire+4
      printf "%c%cFS%c%c%c%c%c%c%c%c%c%c", int(len/256), len%256, 1, 0, 0, 1, 0, 0, 0, 0, 0, 0
      for (i=1; i<=n; i++) {
        printf "%c%s", length(p[i]), p[i]
      }
      printf "%c%c%c%c%c", 0, 0, 1, 0, 1
    }'
    [ "$1" = socat ] || sleep 2
  } | (ulimit -f 4; fsr_dns_run "$@") > "$reply" 2>/dev/null || exit 1
  if command -v hexdump >/dev/null 2>&1; then
    hexdump -v -e '1/1 "%u "' "$reply"
  else
    od -An -v -tu1 "$reply"
  fi | awk '
    function word(p) {return b[p]*256+b[p+1]}
    function skip_name() {
      while (1) {
        if (p>n) exit 1
        if (b[p]==0) {p++; return}
        if (b[p]==192 && b[p+1]==12) {p+=2; return}
        if (b[p]>63) exit 1
        p+=b[p]+1
      }
    }
    {for (i=1;i<=NF;i++) b[++n]=$i}
    END {
      # Exact frame, matching ID, standard non-truncated NOERROR reply.
      if (n<16 || word(1)!=n-2 || b[3]!=70 || b[4]!=83 ||
          !(b[5]==128 || b[5]==129 || b[5]==132 || b[5]==133) ||
          b[6]%16 || word(7)!=1 || word(9)<1) exit 1
      p=15; skip_name()
      if (p+3>n || word(p)!=1 || word(p+2)!=1) exit 1
      p+=4
      found=0
      for (a=1;a<=word(9);a++) {
        skip_name()
        if (p+9>n) exit 1
        if (word(p)==1 && word(p+2)==1 && word(p+8)==4) {
          print b[p+10] "." b[p+11] "." b[p+12] "." b[p+13]
          found=1
        }
        p+=10+word(p+8)
      }
      if (!found) exit 1
    }'
)

fsr_smartdns_tcp() (
  fsr_dns_tcp_query 127.0.0.1 "$1" example.com
)

# Require an A answer for the question. A Server/Address header alone,
# the router's default resolver and a successful exit with no answer do not count.
fsr_smartdns_answer() (
  port="$(fsr_smartdns_port)"
  if command -v dig >/dev/null 2>&1; then
    answer="$(fsr_dns_run dig -r @127.0.0.1 -p "$port" +tries=1 +time=2 +short example.com. A 2>/dev/null)" || exit 1
  else
    if command -v nslookup >/dev/null 2>&1; then set -- nslookup
    else set -- busybox nslookup; fi
    rc=0
    raw="$(LC_ALL=C fsr_dns_run "$@" -type=A "-port=$port" example.com. 127.0.0.1 2>&1)" || rc=$?
    if [ "$rc" != 0 ] && [ -z "$raw" ]; then
      # fsr_dns_watch discards stderr; detect minimal BusyBox nslookup without -port=.
      _help="$(LC_ALL=C "$@" -h </dev/null 2>&1 || true)"
      case "$_help" in
        *[Uu]sage:*)
          case "$_help" in *-port*) ;; *) raw="Usage:" ;; esac ;;
      esac
    fi
    case "$raw" in
      *[Uu]sage:*|*'invalid option'*|*'unrecognized option'*|*'illegal option'*|*'unknown option'*|*'bad option'*)
        answer="$(fsr_smartdns_tcp "$port")" || exit 1 ;;
      *)
        [ "$rc" = 0 ] || exit 1
        answer="$(printf '%s\n' "$raw" | awk '
          $1=="Name:" {ok=($2=="example.com" || $2=="example.com."); next}
          ok && $1=="Address:" {print $2}')" ;;
    esac
  fi
  printf '%s\n' "$answer" | awk -F. '
    NF==4 && /^[0-9.]+$/ {
      for (i=1;i<=4;i++) if ($i=="" || length($i)>3 || $i>255) next
      if ($1>0 && $1!=127 && $1<224) found=1
    }
    END {exit !found}'
)

# Reserve the DNS port for one owner, including LAN-only and IPv6 binds.
# Check socket inodes because several processes can share a name or a port.
fsr_smartdns_state() (
  # A redirect needs both protocols on the actual LAN address and loopback.
  # The ordinary inventory also supports old loopback-only installations.
  lan="${1:-}"
  port="$(printf '%04X' "$(fsr_smartdns_port)")" || { echo unknown; exit; }
  set -- /proc/net/udp /proc/net/tcp
  for file in /proc/net/udp6 /proc/net/tcp6; do
    [ ! -e "$file" ] || set -- "$@" "$file"
  done
  sockets="$(awk -v p="$port" '
    ($4=="07" && FILENAME~/udp/) || ($4=="0A" && FILENAME~/tcp/) {
      split($2, a, ":")
      if (a[2]==p) print $10, $4, a[1]
    }' "$@" 2>/dev/null)" || { echo unknown; exit; }
  if [ -z "$sockets" ]; then echo free; exit; fi
  fsr_pid_running "$FSR_RUN/smartdns.pid" smartdns || { echo foreign; exit; }
  ls -l "/proc/$_fsr_pid/fd" 2>/dev/null | awk -v listeners="$sockets" -v lan="$lan" '
    {fd[$NF]=1}
    END {
      n=split(listeners, rows, "\n")
      for (i=1;i<=n;i++) {
        split(rows[i], s, " ")
        if (!(("socket:[" s[1] "]") in fd)) {print "foreign"; exit}
        if (s[2]=="07" && s[3]~/^(0100007F|7F000001)$/) loop=s[3]
        sock[s[3],s[2]]=1
      }
      if (lan!="") {
        split(lan,o,".")
        # /proc/net encodes IPv4 words in native byte order (including MIPS).
        ip=loop=="0100007F" ? sprintf("%02X%02X%02X%02X",o[4],o[3],o[2],o[1]) : sprintf("%02X%02X%02X%02X",o[1],o[2],o[3],o[4])
        if (loop=="" || !sock[loop,"0A"] || !sock[ip,"07"] || !sock[ip,"0A"]) {
          print "partial"; exit
        }
        for (i=1;i<=n;i++) {
          split(rows[i], s, " ")
          if (s[3]!=loop && s[3]!=ip) {print "partial"; exit}
        }
      }
      print loop!="" ? "owned" : "unknown"
    }'
)

# Read-only projection for status and diagnostics. Never write during a poll.
fsr_dns_effective() {
  FSR_DNS_STATE="$(fsr_smartdns_state)"
  FSR_DNS_LAN=false
  if [ "$FSR_DNS_STATE" = owned ] && [ "$SMARTDNS_MODE" = local ] && [ "$MOD_SMARTDNS" = 1 ] &&
     [ -f "$FSR_RUN/dns.active" ] && [ ! -L "$FSR_RUN/dns.active" ] &&
     read -r _sd_owner _sd_port _sd_dev _sd_addr < "$FSR_RUN/dns.active" &&
     [ "$_sd_dev" = "$LAN_IFACE" ] && [ "$_sd_port" = "$(fsr_smartdns_port)" ] &&
     [ "$_sd_owner" = "$(cat "$FSR_RUN/smartdns.pid" 2>/dev/null)" ]; then
    FSR_DNS_LAN=true
  fi
  if [ "$FSR_DNS_STATE" = foreign ]; then
    SMARTDNS_MODE=external
    MOD_SMARTDNS=0
  fi
}

# Installation and startup can persist the non-managing mode. A diagnostic
# request only computes the effective state above. Publish both keys together.
fsr_dns_park() (
  [ "${SMARTDNS_MODE:-}" != external ] || [ "${MOD_SMARTDNS:-0}" != 0 ] || exit 0
  fsr_in_operation || fsr_begin_operation || exit 1
  fsr_load_conf
  [ "$FSR_CONF_LOADED" = 1 ] && [ ! -L "$FSR_CONF" ] && [ "$(fsr_smartdns_state)" = foreign ] || exit 1
  (
    umask 077
    dest="$FSR_CONF"
    FSR_CONF="$(mktemp "$FSR_RUN/dns-conf.XXXXXX")" || exit 1
    trap 'rm -f "$FSR_CONF"' 0
    cp "$dest" "$FSR_CONF" && fsr_set_conf SMARTDNS_MODE external &&
      fsr_set_conf MOD_SMARTDNS 0 && fsr_restore_file "$FSR_CONF" "$dest" 600
  )
)

# PID files can survive a crash and the kernel may reuse a process number.
# Match both private arguments even when opkg replaced the executable on disk.
fsr_owns_pid() {
  case "$1" in ''|0*|1|*[!0-9]*) return 1 ;; esac
  [ "${#1}" -le 7 ] && [ -r "/proc/$1/cmdline" ] || return 1
  tr '\000' '\n' 2>/dev/null < "/proc/$1/cmdline" |
    awk -v kind="$2" -v etc="$FSR_ETC" -v run="$FSR_RUN" -v www="$FSR_WWW" \
        -v httpd="$FSR_HTTPD" -v wd="$FSR_SCRIPTS/usque-watchdog.sh" \
        -v cli="$FSR_SBIN/warp-cli" -v iface="${USQUE_IFACE:-usque0}" -v event="$FSR_SCRIPTS/warp-country.sh" \
        -v bin="$FSR_USQUE_BIN" -v dir="$FSR_USQUE_DIR" -v standard="$FSR_WARP_DEFAULT_SNI" '
      NR==1 { exe=$0; name=exe; sub(/^.*\//,"",name) }
      NR==2 { first=$0 }
      NR==3 { second=$0 }
      prev=="-f" && $0==etc "/lighttpd.conf" {light=1}
      prev=="-h" && $0==www {web=1}
      prev=="-c" && $0==etc "/smartdns.conf" {dns=1}
      prev=="-p" && $0==run "/smartdns.pid" {pid=1}
      prev=="-c" && ($0==dir "/config.json" || $0==run "/usque-profile.json") {cfg=1}
      prev=="--on-connect" && $0==dir "/on-connect.sh" {hook=1}
      $0=="nativetun" {tun=1}
      $0=="--http2" {http2=1}
      exe==cli && first=="-awg" {arg[NR]=$0}
      exe==cli && NR%2==0 {
        if ($0 !~ /^-(config|tun|status-file|route-hook|sni|port|endpoint|transport|timeout|donor|ovpn|ovpn-route|wg|expect)$/) bad=1
        if ($0!="-ovpn" && ++seen[$0]>1) bad=1
      }
      prev=="-ovpn-route" && $0!="auto" {bad=1}
      prev=="-config" && $0==dir "/config.json" {profile++}
      prev=="-tun" && $0==iface {device++}
      prev=="-status-file" && $0==run "/usque-loc" {status++}
      prev=="-route-hook" && $0==event {callback++}
      $0=="-s" || $0=="-sni" {sni_flags++}
      prev=="-s" || prev=="-sni" {sni=$0; sni_values++}
      {prev=$0}
      END {
        if (kind=="panel") exit !(name==httpd && ((name=="lighttpd" && light) || (name=="uhttpd" && web)))
        if (kind=="watchdog") exit !((exe==wd && first=="loop") ||
          ((name=="sh" || name=="ash") && first==wd && second=="loop"))
        owned_cli=(exe==cli && !bad && NR%2==1 && profile==1 && device==1 && status==1 && callback==1)
        # Exact foreground AWG command, distinct from donor and preview clients.
        awg=(exe==cli && NR==10 && first=="-awg" && second=="-config" && arg[4]==dir "/awg.json" &&
          arg[5]=="-tun" && arg[6]==iface && arg[7]=="-status-file" && arg[8]==run "/usque-loc" &&
          arg[9]=="-route-hook" && arg[10]==event)
        if (kind=="warp-cli") exit !owned_cli
        if (kind=="awg") exit !awg
        if (kind=="usque_transport") {
          if (awg) print "awg"
          else if (owned_cli) print "h3"
          else if (exe==bin && cfg && hook && tun) print (http2 ? "h2" : "h3")
          else exit 1
          exit 0
        }
        if (kind=="usque" && awg) exit 0
        if (kind=="usque" || kind=="usque_sni") {
          if (!owned_cli && !(exe==bin && cfg && hook && tun)) exit 1
          if (kind=="usque_sni") {
            if (sni_flags>1 || sni_flags!=sni_values) exit 1
            print (sni_flags ? sni : standard)
          }
          exit 0
        }
        if (kind=="smartdns") exit !(name=="smartdns" && dns && pid)
        exit 1
      }'
}

fsr_owns_smartdns() { fsr_owns_pid "$1" smartdns; }

fsr_pid_running() {
  [ -f "$1" ] && [ ! -L "$1" ] && _fsr_pid="$(cat "$1" 2>/dev/null)" &&
    fsr_owns_pid "$_fsr_pid" "$2" && kill -0 "$_fsr_pid" 2>/dev/null
}

fsr_stop_pid() (
  [ ! -L "$1" ] || exit 1
  [ -e "$1" ] || exit 0
  [ -f "$1" ] || exit 1
  pid="$(cat "$1")" || exit 1
  # Do not turn an inaccessible live process into a successful stop.
  case "$pid" in
    ''|0*|1|*[!0-9]*) ;;
    *) if [ -d "/proc/$pid" ] && [ ! -r "/proc/$pid/cmdline" ]; then exit 1; fi ;;
  esac
  if fsr_owns_pid "$pid" "$2"; then
    kill -TERM "$pid" 2>/dev/null || { ! fsr_owns_pid "$pid" "$2" || exit 1; }
    for delay in 1 2 3; do
      fsr_owns_pid "$pid" "$2" || break
      sleep 1
    done
    if fsr_owns_pid "$pid" "$2"; then
      [ "$2" = smartdns ] || exit 1
      kill -KILL "$pid" 2>/dev/null || exit 1
      sleep 1
      if fsr_owns_pid "$pid" "$2"; then exit 1; fi
    fi
  fi
  # A new owner may have written a fresh PID while the old process exited.
  [ ! -e "$1" ] || { [ "$(cat "$1")" = "$pid" ] && rm -f "$1"; }
)

# Runtime flags and probe candidates are private, atomic and never sourced.
fsr_warp_state() (
  umask 077
  case "$1" in awg-failed|warp-exit-failed|usque-fails|usque-failopen|usque-mode|usque-sni|usque-candidate|usque-probe-time|opera-auto|opera-endpoint|opera-fails|opera-failopen|opera-last.log|opera-last-reason|active-tunnel) ;; *) exit 1 ;; esac
  [ ! -d "$FSR_RUN/$1" ] || exit 1
  tmp="$(mktemp "$FSR_RUN/$1.XXXXXX")" || exit 1
  trap 'rm -f "$tmp"' 0
  printf '%s\n' "$2" > "$tmp" && mv -f "$tmp" "$FSR_RUN/$1"
)

# Only these two fixed package locations are eligible for an FSR-owned child.
fsr_hev_binary() {
  for _hev_bin in "$FSR_BIN/hev-socks5-tunnel" "$FSR_SBIN/hev-socks5-tunnel"; do
    [ -f "$_hev_bin" ] && [ -x "$_hev_bin" ] && return 0
  done
  return 1
}

# A preference is sufficient for reconciliation, never for claiming traffic.
# A ledger from the preceding release may have no active-tunnel marker yet.
fsr_route_iface() {
  if [ -f "$FSR_RUN/active-tunnel" ] && [ ! -L "$FSR_RUN/active-tunnel" ] &&
     read -r _selected < "$FSR_RUN/active-tunnel"; then
    case "$_selected" in opera0|"$USQUE_IFACE") echo "$_selected"; return ;; esac
  fi
  if [ -f "$FSR_RUN/routes.applied" ] && [ ! -L "$FSR_RUN/routes.applied" ] &&
     read -r _kind _dev _metric _table < "$FSR_RUN/routes.applied" &&
     [ "$_kind $_dev $_metric" = "default opera0 $FSR_ROUTE_METRIC" ]; then
    echo opera0
  else
    echo "$USQUE_IFACE"
  fi
}

fsr_route_active() {
  [ -f "$FSR_RUN/routes.applied" ] && [ ! -L "$FSR_RUN/routes.applied" ] &&
    read -r _kind _dev _metric _table < "$FSR_RUN/routes.applied" &&
    [ "$_kind $_dev $_metric $_table" = "default $1 $FSR_ROUTE_METRIC $ROUTE_TABLE" ] &&
    fsr_warp_link_up "$1" || return 1
  fsr_table_routes "$ROUTE_TABLE" | awk -v dev="$1" -v metric="$FSR_ROUTE_METRIC" '
    $1=="default" {
      if ($2!="dev" || $3!=dev) exit 1
      for (i=4; i<NF; i++) if ($i=="metric" && $(i+1)==metric) found=1
    } END {if (!found) exit 1}'
}

fsr_warp_effective() {
  WARP_MODE="$USQUE_TRANSPORT"
  if [ "$WARP_MODE" = awg ]; then WARP_IP=""; WARP_PORT=""; return 0; fi
  WARP_IP="$USQUE_ENDPOINT"
  WARP_PORT="$USQUE_PORT"
  if [ "$WARP_MODE" = auto ]; then
    WARP_MODE=h3
    if [ "$(cat "$FSR_RUN/usque-mode" 2>/dev/null)" = h2 ]; then
      WARP_MODE=h2
      # An alternate QUIC port is not a TCP endpoint. During automatic
      # fallback use the registered H2 address and preserve the H3 choice.
      case "$WARP_PORT" in ''|443) ;; *) WARP_IP=""; WARP_PORT=443 ;; esac
    fi
  fi
  # A watchdog pick is temporary and valid only for the measured transport.
  if [ -f "$FSR_RUN/usque-candidate" ] && [ ! -L "$FSR_RUN/usque-candidate" ] &&
     read -r _ip _port _mode < "$FSR_RUN/usque-candidate" &&
     [ "$_mode" = "$WARP_MODE" ] && fsr_warp_pair "$_ip" "$_port"; then
    WARP_IP="$_ip"
    WARP_PORT="$_port"
  fi
}

fsr_warp_profile() (
  umask 077
  tmp="$(mktemp "$FSR_RUN/usque-profile.XXXXXX")" || exit 1
  trap 'rm -f "$tmp"' 0
  [ ! -d "$FSR_RUN/usque-profile.json" ] && fsr_warp_ip "$WARP_IP" &&
    jq -se --arg ip "$WARP_IP" '
      select(length==1) | .[0] | select(type=="object") |
      .endpoint_v4=$ip | .endpoint_h2_v4=$ip' "$FSR_USQUE_DIR/config.json" > "$tmp" &&
    chmod 600 "$tmp" && mv -f "$tmp" "$FSR_RUN/usque-profile.json"
)

fsr_warp_cli_installed() {
  [ -f "$FSR_SBIN/warp-cli" ] && [ -x "$FSR_SBIN/warp-cli" ] && [ ! -L "$FSR_SBIN/warp-cli" ]
}

fsr_warp_cli_running() (
  fsr_warp_pidfile
  fsr_pid_running "$_pidfile" warp-cli
)

fsr_awg_running() (
  fsr_warp_pidfile
  fsr_pid_running "$_pidfile" awg
)

fsr_awg_ready() (
  [ "$USQUE_TRANSPORT" = awg ] && fsr_usque_managed &&
    fsr_awg_running && fsr_warp_link_up "$USQUE_IFACE" || exit 1
  USQUE_LOC=""; USQUE_COLO=""
  fsr_read_warp_trace "$USQUE_IFACE" && [ -n "$_warp" ] &&
    [ -n "$USQUE_LOC" ] && [ -n "$USQUE_COLO" ]
)

fsr_warp_active_transport() (
  fsr_warp_pidfile
  mode="$(fsr_pid_running "$_pidfile" usque_transport)" || exit 1
  printf '%s\n' "$mode"
)

fsr_warp_process_pid() (
  if fsr_usque_managed; then
    fsr_warp_pidfile
    fsr_pid_running "$_pidfile" usque && printf '%s\n' "$_fsr_pid"
  else
    pidof usque 2>/dev/null | awk '{print $1}'
  fi
)

# Shared by the managed Keenetic and procd launchers. Leave the registered
# WARP profile untouched and keep the PID of the foreground tunnel.
fsr_exec_usque() {
  fsr_usque_managed && fsr_valid_ifname "$USQUE_IFACE" && fsr_ensure_run_dir || return 1
  umask 077
  export GOMEMLIMIT="${GOMEMLIMIT_MB}MiB"
  if [ "$USQUE_TRANSPORT" = awg ]; then
    fsr_warp_cli_installed && [ ! -L "$FSR_USQUE_DIR/awg.json" ] || return 1
    if [ -z "${SSL_CERT_FILE:-}" ] && [ -r /opt/etc/ssl/certs/ca-certificates.crt ]; then
      export SSL_CERT_FILE=/opt/etc/ssl/certs/ca-certificates.crt
    fi
    exec "$FSR_SBIN/warp-cli" -awg -config "$FSR_USQUE_DIR/awg.json" \
      -tun "$USQUE_IFACE" -status-file "$FSR_RUN/usque-loc" \
      -route-hook "$FSR_SCRIPTS/warp-country.sh"
  fi
  if [ "$WARP_EXIT_MODE" != auto ] && [ ! -e "$FSR_RUN/warp-exit-failed" ]; then
    . "$FSR_SCRIPTS/warp-country.sh" || return 1
    # A preparation failure must not leave the router without its regular tunnel.
    fsr_exit_launch live "$FSR_RUN" "$FSR_ETC" ||
      fsr_warp_state warp-exit-failed "${EXIT_REASON:-donor_failed}" || return 1
  fi
  fsr_warp_effective
  _cfg="$FSR_USQUE_DIR/config.json"
  if [ -n "$WARP_IP" ]; then
    fsr_warp_profile || return 1
    _cfg="$FSR_RUN/usque-profile.json"
  else
    rm -f "$FSR_RUN/usque-profile.json" || return 1
  fi
  set -- -c "$_cfg" nativetun -n "$USQUE_IFACE" -S --always-reconnect \
    --on-connect "$FSR_USQUE_DIR/on-connect.sh" --on-disconnect "$FSR_USQUE_DIR/on-disconnect.sh"
  if [ "$WARP_MODE" = h2 ]; then set -- "$@" --http2; fi
  if [ -n "$WARP_PORT" ]; then set -- "$@" -P "$WARP_PORT"; fi
  fsr_warp_sni || return 1
  if [ -n "$WARP_SNI" ]; then set -- "$@" -s "$WARP_SNI"; fi
  cd "$FSR_USQUE_DIR" || return 1
  exec "$FSR_USQUE_BIN" "$@"
}

fsr_warp_pidfile() {
  if [ "$FSR_PLATFORM" = openwrt ]; then _pidfile="$FSR_RUN/usque.pid"
  else _pidfile=/opt/var/run/usque.pid; fi
}

# procd may still be restarting. Inspect the same owned process we check for
# liveness, never advertise a requested name as observed on a stopped tunnel.
fsr_warp_active_sni() (
  fsr_warp_pidfile
  sni="$(fsr_pid_running "$_pidfile" usque_sni)" || exit 1
  fsr_valid_sni "$sni" && printf '%s\n' "$sni"
)

fsr_warp_running() {
  if [ "$1" = true ]; then
    fsr_warp_pidfile
    fsr_pid_running "$_pidfile" usque
  else
    # Read-only observation of an external tunnel never grants ownership.
    pidof usque >/dev/null 2>&1
  fi
}

fsr_warp_link_up() {
  ip link show "$1" 2>/dev/null | grep -Eq '(<|,)UP(,|>)|state UP([[:space:]]|$)'
}

# Interface, managed, policy count, receive bytes, trace, now. Never report
# a live tunnel just because an interface survived a failed handshake.
fsr_warp_health() {
  if [ -f "$FSR_RUN/usque-failopen" ] && { [ "$1" = true ] || [ "$MOD_YOUTUBE_IPTV" = 1 ]; }; then
    echo degraded
  elif [ "$1" != true ] || ! fsr_warp_running "$2"; then
    echo down
  elif [ "$3" = 0 ] || { [ "$4" = 0 ] && [ -z "$5" ]; }; then
    echo degraded
  else
    if [ -s "$FSR_RUN/usque-fails" ] && read -r _n _ts < "$FSR_RUN/usque-fails"; then
      case "$_n" in ''|0|*[!0-9]*) ;;
        *) case "$_ts" in ''|*[!0-9]*) _ts="$(stat -c %Y "$FSR_RUN/usque-fails" 2>/dev/null || echo 0)" ;; esac
           if [ "$_ts" -le "$6" ] && [ "$_ts" -ge "$(($6 - 150))" ]; then echo degraded; return; fi ;;
      esac
    fi
    echo ok
  fi
}

# Keep only public exit metadata. Never store trace IP, headers or account data.
fsr_warp_trace() {
  curl -q -fsS --noproxy '*' --interface "$1" -m 4 https://www.cloudflare.com/cdn-cgi/trace 2>/dev/null
}

fsr_cache_warp_trace() {
  # timestamp interface:ifindex country colo [warp]. Read older caches too.
  _trace_fields="$(printf '%s\n' "$2" | tr -d '\r' | awk -F= '
    $1=="warp" {warp=$2}
    $1=="loc" && $2 ~ /^[A-Z][A-Z]$/ {loc=$2}
    $1=="colo" && $2 ~ /^[A-Z][A-Z][A-Z]$/ {colo=$2}
    END {
      if (warp!="on" && warp!="plus") {print "- -"; exit}
      print (loc ? loc : "-"), (colo ? colo : "-"), warp
    }')"
  _trace_idx="$(cat "/sys/class/net/$1/ifindex" 2>/dev/null || echo 0)"
  (umask 077
    printf '%s %s:%s %s\n' "$(date +%s)" "$1" "$_trace_idx" "$_trace_fields" > "$FSR_RUN/usque-loc.$$" &&
      mv -f "$FSR_RUN/usque-loc.$$" "$FSR_RUN/usque-loc"
  )
}

fsr_read_warp_trace() {
  [ -r "$FSR_RUN/usque-loc" ] || return 1
  IFS=' ' read -r _time _link _loc _colo _warp < "$FSR_RUN/usque-loc" || return 1
  case "$_warp" in ''|on|plus) ;; *) return 1 ;; esac
  case "$_time" in ''|*[!0-9]*) return 1 ;; esac
  [ "$_link" = "$1:$(cat "/sys/class/net/$1/ifindex" 2>/dev/null || echo 0)" ] || return 1
  _ttl=600
  [ "$_loc" != - ] || _ttl=60
  _age=$(($(date +%s) - _time))
  [ "$_age" -ge 0 ] && [ "$_age" -lt "$_ttl" ] || return 1
  case "$_loc" in [A-Z][A-Z]) USQUE_LOC="$_loc" ;; esac
  case "$_colo" in [A-Z][A-Z][A-Z]) USQUE_COLO="$_colo" ;; esac
}

fsr_warp_location() {
  USQUE_LOC=""
  USQUE_COLO=""
  if [ "$2" != true ]; then
    if fsr_warp_cli_running || fsr_awg_running; then return 0; fi
    [ ! -f "$FSR_RUN/usque-loc" ] || rm -f "$FSR_RUN/usque-loc"
    return 0
  fi
  if ! fsr_read_warp_trace "$1"; then
    # A newly created CLI TUN publishes its own already-verified observation.
    # Do not race it with a second curl between interface creation and publish.
    if [ ! -s "$FSR_RUN/usque-loc" ] && { fsr_warp_cli_running || fsr_awg_running; }; then return 0; fi
    # Write a short-lived negative entry before the request so a stalled
    # request cannot cause a new probe from every concurrent browser poll.
    fsr_cache_warp_trace "$1" "" || return 1
    _result="$(fsr_warp_trace "$1")" || _result=""
    fsr_cache_warp_trace "$1" "$_result" && fsr_read_warp_trace "$1"
  fi
}

fsr_ensure_csrf_token() {
  fsr_ensure_run_dir
  _tf="$FSR_RUN/csrf.token"
  if [ ! -s "$_tf" ]; then
    _tok=""
    if command -v sha256sum >/dev/null 2>&1 && [ -r /dev/urandom ]; then
      _tok="$(head -c 32 /dev/urandom 2>/dev/null | sha256sum 2>/dev/null | awk '{print substr($1,1,32)}')"
    fi
    if [ -z "$_tok" ] && command -v hexdump >/dev/null 2>&1 && [ -r /dev/urandom ]; then
      _tok="$(hexdump -n 16 -v -e '/1 "%02x"' /dev/urandom 2>/dev/null)"
    fi
    [ -z "$_tok" ] && _tok="$(printf '%s%s' "$(date '+%s')" "$$" | cksum | awk '{print $1$2}')$(date '+%s')"
    printf '%s' "$_tok" > "$_tf"
    chmod 600 "$_tf" 2>/dev/null || true
  fi
  cat "$_tf" 2>/dev/null
}
