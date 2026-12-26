#!/bin/sh
# FSR common shell library (POSIX / BusyBox ash — hardened v0.3)
# POSIX sh has no portable way to discover a sourced file's path.
_fsr_lib="${FSR_LIB:-${SCRIPT_DIR:-./scripts}/lib.sh}"
. "${_fsr_lib%/*}/platform.sh"
fsr_platform_init
FSR_VERSION=0.3.5

fsr_ensure_run_dir() {
  [ ! -L "$FSR_RUN" ] || return 1
  if [ ! -d "$FSR_RUN" ]; then
    (umask 077 && mkdir -p "$FSR_RUN") || return 1
  fi
}

# Serialize CGI writes, network rollback and component installation.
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
# Call once at an entry point, before any side effect. Internal service and
# route helpers run under this same reservation without acquiring it again.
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
      OPERA_ENABLED)           case "$_v" in 0|1) OPERA_ENABLED="$_v" ;; esac ;;
      OPERA_REGION)            case "$_v" in EU|AM|AS) OPERA_REGION="$_v" ;; esac ;;
      WARP_WATCHDOG)           WARP_WATCHDOG="$_v" ;;
      USQUE_TRANSPORT)         USQUE_TRANSPORT="$_v" ;;
      GOMEMLIMIT_MB)           GOMEMLIMIT_MB="$_v" ;;
    esac
  done < "$FSR_CONF"
}

fsr_set_conf() (
  key="$1"
  fsr_valid_conf_key "$key" || exit 1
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
      $0 ~ "^" k "=" { print k "=\"" v "\""; found = 1; next }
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

# A snapshot is published only after every present file has been copied.
# Recompute the inventory locally instead of following paths in a manifest.
fsr_snapshot_manifest() (
  cd "$1" || exit 1
  set +f
  LC_ALL=C; export LC_ALL
  for _file in fsr.conf presets/*.list fsr-smartdns.conf lighttpd.conf S97usque \
      usque/config.json usque/routes.sh usque/on-connect.sh usque/on-disconnect.sh; do
    [ ! -L "$_file" ] || exit 1
    [ -e "$_file" ] || continue
    [ -f "$_file" ] && sha256sum "$_file" || exit 1
  done
)

fsr_snapshot_valid() (
  [ -d "$1" ] && [ ! -L "$1" ] && [ -f "$1/fsr.conf" ] && [ -s "$1/fsr.conf" ] || exit 1
  for _part in fsr.conf presets usque meta.txt manifest; do
    [ ! -L "$1/$_part" ] || exit 1
  done
  FSR_CONF="$1/fsr.conf"
  fsr_load_conf || exit 1
  [ "$FSR_CONF_LOADED" = 1 ] || exit 1
  case "$ROUTE_TABLE" in 19[0-9]) ;; *) exit 1 ;; esac
  case "$FSR_PORT" in ''|*[!0-9]*) exit 1 ;; esac
  [ "$FSR_PORT" -gt 0 ] && [ "$FSR_PORT" -le 65535 ] &&
    fsr_valid_ifname "$LAN_IFACE" && fsr_valid_ifname "$USQUE_IFACE" || exit 1
  for _part in presets usque; do
    [ ! -e "$1/$_part" ] || [ -d "$1/$_part" ] || exit 1
  done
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
  [ ! -L "$FSR_PRESETS" ] || exit 1
  if [ -e "$FSR_PRESETS" ]; then
    [ -d "$FSR_PRESETS" ] && [ -r "$FSR_PRESETS" ] && [ -x "$FSR_PRESETS" ] || exit 1
    for _pf in "$FSR_PRESETS"/*.list; do
      fsr_backup_file "$_pf" "$stage/presets/${_pf##*/}" 600 || exit 1
    done
  fi
  if fsr_usque_owned; then
    mkdir "$stage/usque" || exit 1
    for _name in config.json routes.sh on-connect.sh on-disconnect.sh; do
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
  case "${SMARTDNS_PORT:-}" in
    ''|*[!0-9]*|5353) echo 5354 ;;
    *) printf '%s\n' "$SMARTDNS_PORT" ;;
  esac
}

# PID files can survive a crash and the kernel may reuse a process number.
# Match both private arguments even when opkg replaced the executable on disk.
fsr_owns_pid() {
  case "$1" in ''|0*|1|*[!0-9]*) return 1 ;; esac
  [ "${#1}" -le 7 ] && [ -r "/proc/$1/cmdline" ] || return 1
  tr '\000' '\n' 2>/dev/null < "/proc/$1/cmdline" |
    awk -v kind="$2" -v etc="$FSR_ETC" -v run="$FSR_RUN" -v www="$FSR_WWW" \
        -v httpd="$FSR_HTTPD" -v wd="$FSR_SCRIPTS/usque-watchdog.sh" \
        -v bin="$FSR_USQUE_BIN" -v dir="$FSR_USQUE_DIR" '
      NR==1 { exe=$0; name=exe; sub(/^.*\//,"",name) }
      NR==2 { first=$0 }
      NR==3 { second=$0 }
      prev=="-f" && $0==etc "/lighttpd.conf" {light=1}
      prev=="-h" && $0==www {web=1}
      prev=="-c" && $0==etc "/smartdns.conf" {dns=1}
      prev=="-p" && $0==run "/smartdns.pid" {pid=1}
      prev=="-c" && $0==dir "/config.json" {cfg=1}
      prev=="--on-connect" && $0==dir "/on-connect.sh" {hook=1}
      $0=="nativetun" {tun=1}
      {prev=$0}
      END {
        if (kind=="panel") exit !(name==httpd && ((name=="lighttpd" && light) || (name=="uhttpd" && web)))
        if (kind=="watchdog") exit !((exe==wd && first=="loop") ||
          ((name=="sh" || name=="ash") && first==wd && second=="loop"))
        if (kind=="usque") exit !(exe==bin && cfg && hook && tun)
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
