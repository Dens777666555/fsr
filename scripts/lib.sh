#!/bin/sh
# FSR common shell library (POSIX / BusyBox ash — hardened v0.3)
# POSIX sh has no portable way to discover a sourced file's path.
_fsr_lib="${FSR_LIB:-${SCRIPT_DIR:-./scripts}/lib.sh}"
. "${_fsr_lib%/*}/platform.sh"
fsr_platform_init
FSR_VERSION=0.3.2

fsr_ensure_run_dir() {
  [ ! -L "$FSR_RUN" ] || return 1
  if [ ! -d "$FSR_RUN" ]; then
    (umask 077 && mkdir -p "$FSR_RUN") || return 1
  fi
}

# Reserve the same slot while arming a network change and while installing.
# A running 0.3.1 updater may still hold its old lock during handover.
fsr_update_lock() {
  [ ! -d "$FSR_RUN/updater.lock" ] &&
    (umask 077; mkdir "$FSR_RUN/update.lock" 2>/dev/null)
}

fsr_update_unlock() {
  rmdir "$FSR_RUN/update.lock" 2>/dev/null || true
}

# An external D2K update can outlive the process that requested it.
fsr_d2k_busy() {
  [ "$FSR_PLATFORM" = keenetic_entware ] && [ -r /opt/d2k/state/update.json ] &&
    jq -e '.busy=="installing"' /opt/d2k/state/update.json >/dev/null 2>&1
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
    WARP_WATCHDOG|USQUE_TRANSPORT|GOMEMLIMIT_MB|OPERA_ENABLED|OPERA_REGION)
      return 0 ;;
    *)
      return 1 ;;
  esac
}

fsr_load_conf() {
  # Safe defaults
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
  WARP_WATCHDOG="1"
  USQUE_TRANSPORT="auto"
  GOMEMLIMIT_MB="16"

  # Safe line-by-line parser with strict allowlist (NEVER dot-source untrusted conf!)
  [ -r "$FSR_CONF" ] || return 0
  while IFS= read -r _line || [ -n "$_line" ]; do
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
    _v="$(fsr_sanitize_conf_val "$_v")"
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
      OPERA_ENABLED)           case "$_v" in 0|1) OPERA_ENABLED="$_v" ;; esac ;;
      OPERA_REGION)            case "$_v" in EU|AM|AS) OPERA_REGION="$_v" ;; esac ;;
      WARP_WATCHDOG)           WARP_WATCHDOG="$_v" ;;
      USQUE_TRANSPORT)         USQUE_TRANSPORT="$_v" ;;
      GOMEMLIMIT_MB)           GOMEMLIMIT_MB="$_v" ;;
    esac
  done < "$FSR_CONF"
}

fsr_set_conf() {
  key="$1"
  fsr_valid_conf_key "$key" || return 1
  val="$(fsr_sanitize_conf_val "$2")"
  tmp="$FSR_CONF.tmp.$$"
  mkdir -p "$FSR_ETC"
  if [ -f "$FSR_CONF" ]; then
    awk -v k="$key" -v v="$val" '
      BEGIN { found = 0 }
      $0 ~ "^" k "=" { print k "=\"" v "\""; found = 1; next }
      { print }
      END { if (!found) print k "=\"" v "\"" }
    ' "$FSR_CONF" > "$tmp"
  else
    printf '%s="%s"\n' "$key" "$val" > "$tmp"
  fi
  chmod 600 "$tmp" 2>/dev/null || true
  mv "$tmp" "$FSR_CONF"
}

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

fsr_detect_arch() {
  if command -v opkg >/dev/null 2>&1; then
    _oa="$(opkg print-architecture 2>/dev/null | awk '{print $2}' | tr '\n' ' ')"
    case "$_oa" in
      *aarch64*) echo "arm64"; return ;;
      *armv7*|*arm_cortex-a*)   echo "armv7"; return ;;
      *armv6*)   echo "armv6"; return ;;
      *armv5*)   echo "armv5"; return ;;
      *mips64el*) echo "mips64le"; return ;;
      *mipsel*)  echo "mipsle"; return ;;
      *mips-*|*mips_*)   echo "mips"; return ;;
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
    mipsel) echo "mipsle" ;;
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

fsr_backup_create() {
  label="${1:-$(date '+%Y%m%d-%H%M%S')}"
  reason="${2:-Ручной бэкап}"
  dest="$FSR_BACKUP/$label"
  mkdir -p "$FSR_BACKUP" "$dest" 2>/dev/null || return 1
  chmod 700 "$FSR_BACKUP" "$dest" 2>/dev/null || true
  if [ -f "$FSR_CONF" ]; then
    cp -f "$FSR_CONF" "$dest/fsr.conf" 2>/dev/null || return 1
    chmod 600 "$dest/fsr.conf" 2>/dev/null || true
  fi
  if [ -d "$FSR_PRESETS" ]; then
    mkdir -p "$dest/presets" 2>/dev/null || return 1
    for _pf in "$FSR_PRESETS"/*.list; do
      [ -f "$_pf" ] || continue
      cp -f "$_pf" "$dest/presets/" 2>/dev/null || return 1
    done
  fi
  if [ "$FSR_PLATFORM" != openwrt ] && [ -d /opt/etc/usque ]; then
    mkdir -p "$dest/usque"
    chmod 700 "$dest/usque" 2>/dev/null || true
    for f in /opt/etc/usque/config.json /opt/etc/usque/routes.sh /opt/etc/usque/on-connect.sh /opt/etc/usque/on-disconnect.sh; do
      if [ -f "$f" ]; then
        cp -f "$f" "$dest/usque/"
        chmod 600 "$dest/usque/$(basename "$f")" 2>/dev/null || true
      fi
    done
  fi
  [ -f "$FSR_ETC/smartdns.conf" ] && cp -f "$FSR_ETC/smartdns.conf" "$dest/fsr-smartdns.conf" && chmod 600 "$dest/fsr-smartdns.conf" 2>/dev/null || true
  if [ "$FSR_PLATFORM" = keenetic_entware ]; then
    [ -f /opt/etc/init.d/S97usque ] && cp -f /opt/etc/init.d/S97usque "$dest/S97usque" && chmod 700 "$dest/S97usque" 2>/dev/null || true
    [ -f "$FSR_ETC/lighttpd.conf" ] && cp -f "$FSR_ETC/lighttpd.conf" "$dest/lighttpd.conf" && chmod 600 "$dest/lighttpd.conf" 2>/dev/null || true
  fi
  printf 'TS=%s\nLABEL=%s\nREASON=%s\n' "$(date '+%Y-%m-%d %H:%M:%S' 2>/dev/null || echo '')" "$label" "$reason" > "$dest/meta.txt" 2>/dev/null || return 1
  rm -f "$FSR_BACKUP/latest"
  ln -s "$dest" "$FSR_BACKUP/latest" 2>/dev/null || printf '%s\n' "$dest" > "$FSR_BACKUP/latest.path"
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
  echo "$dest"
}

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
  case "${SMARTDNS_PORT:-}" in
    ''|*[!0-9]*|5353) echo 5354 ;;
    *) printf '%s\n' "$SMARTDNS_PORT" ;;
  esac
}

# PID files can survive a crash and the kernel may reuse a process number.
# Match both private arguments even when opkg replaced the executable on disk.
fsr_owns_smartdns() {
  case "$1" in ''|0*|1|*[!0-9]*) return 1 ;; esac
  [ -r "/proc/$1/cmdline" ] || return 1
  tr '\000' '\n' < "/proc/$1/cmdline" 2>/dev/null | awk -v c="$FSR_ETC/smartdns.conf" -v p="$FSR_RUN/smartdns.pid" '
    NR==1 { sub(/^.*\//,""); exe=($0=="smartdns") }
    prev=="-c" && $0==c {conf=1}
    prev=="-p" && $0==p {pid=1}
    {prev=$0}
    END {exit !(exe && conf && pid)}'
}

# Keep only public exit metadata. Never store trace IP, headers or account data.
fsr_warp_trace() {
  curl -q -fsS --noproxy '*' --interface "$1" -m 4 https://www.cloudflare.com/cdn-cgi/trace 2>/dev/null
}

fsr_cache_warp_trace() {
  # Format: timestamp interface:ifindex country colo. A dash is a negative result.
  _trace_fields="$(printf '%s\n' "$2" | tr -d '\r' | awk -F= '
    $1=="warp" {warp=$2}
    $1=="loc" && $2 ~ /^[A-Z][A-Z]$/ {loc=$2}
    $1=="colo" && $2 ~ /^[A-Z][A-Z][A-Z]$/ {colo=$2}
    END {
      if (warp!="on" && warp!="plus") {loc=""; colo=""}
      print (loc ? loc : "-"), (colo ? colo : "-")
    }')"
  _trace_idx="$(cat "/sys/class/net/$1/ifindex" 2>/dev/null || echo 0)"
  (umask 077
    printf '%s %s:%s %s\n' "$(date +%s)" "$1" "$_trace_idx" "$_trace_fields" > "$FSR_RUN/usque-loc.$$" &&
      mv -f "$FSR_RUN/usque-loc.$$" "$FSR_RUN/usque-loc"
  )
}

fsr_read_warp_trace() {
  [ -r "$FSR_RUN/usque-loc" ] || return 1
  IFS=' ' read -r _time _link _loc _colo < "$FSR_RUN/usque-loc" || return 1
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
    [ ! -f "$FSR_RUN/usque-loc" ] || rm -f "$FSR_RUN/usque-loc"
    return 0
  fi
  if ! fsr_read_warp_trace "$1"; then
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
