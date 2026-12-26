#!/bin/sh
# FSR common shell library (POSIX / BusyBox ash — hardened v0.2)
PATH=/opt/sbin:/opt/bin:/usr/sbin:/usr/bin:/sbin:/bin
export PATH

FSR_ETC="${FSR_ETC:-/opt/etc/fsr}"
FSR_CONF="${FSR_CONF:-$FSR_ETC/fsr.conf}"
FSR_PRESETS="${FSR_PRESETS:-$FSR_ETC/presets}"
FSR_BACKUP="${FSR_BACKUP:-$FSR_ETC/backup}"
FSR_SHARE="${FSR_SHARE:-/opt/share/fsr}"
FSR_SCRIPTS="${FSR_SCRIPTS:-$FSR_SHARE/scripts}"
FSR_WWW="${FSR_WWW:-$FSR_SHARE/www}"
FSR_RUN="${FSR_RUN:-/tmp/fsr-run}"
FSR_LOG="${FSR_LOG:-/tmp/fsr.log}"
FSR_PID="${FSR_PID:-/opt/var/run/fsr-lighttpd.pid}"

fsr_ensure_run_dir() {
  if [ ! -d "$FSR_RUN" ]; then
    mkdir -p "$FSR_RUN" 2>/dev/null || true
    chmod 700 "$FSR_RUN" 2>/dev/null || true
  fi
}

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
    WARP_WATCHDOG|USQUE_TRANSPORT|GOMEMLIMIT_MB)
      return 0 ;;
    *)
      return 1 ;;
  esac
}

fsr_load_conf() {
  # Safe defaults
  FSR_PORT="8095"
  PROFILE="auto"
  LAN_IFACE="br0"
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

fsr_detect_lan_ip() {
  iface="${1:-br0}"
  ip -4 addr show "$iface" 2>/dev/null | awk '/inet / { sub(/\/.*/, "", $2); print $2; exit }'
}

fsr_detect_lan_subnet() {
  iface="${1:-br0}"
  # Read real kernel route subnet & prefix mask (works for /24, /22, /16, etc.)
  _net="$(ip -4 route show dev "$iface" proto kernel scope link 2>/dev/null | awk '$1 ~ /^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+\/[0-9]+$/ { print $1; exit }')"
  if [ -n "$_net" ] && fsr_valid_ipv4_or_cidr "$_net"; then
    echo "$_net"
    return
  fi
  _ip="$(fsr_detect_lan_ip "$iface")"
  [ -n "$_ip" ] || _ip="192.168.1.1"
  echo "$_ip" | awk -F. '{print $1"."$2"."$3".0/24"}'
}

fsr_detect_arch() {
  if [ -x /opt/bin/opkg ]; then
    _oa="$(/opt/bin/opkg print-architecture 2>/dev/null | awk '{print $2}' | tr '\n' ' ')"
    case "$_oa" in
      *aarch64*) echo "arm64"; return ;;
      *armv7*)   echo "armv7"; return ;;
      *armv6*)   echo "armv6"; return ;;
      *armv5*)   echo "armv5"; return ;;
      *mips64el*) echo "mips64le"; return ;;
      *mipsel*)  echo "mipsle"; return ;;
      *mips-*)   echo "mips"; return ;;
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
  if command -v ndmc >/dev/null 2>&1; then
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
  echo "Keenetic / Netcraze"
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

fsr_valid_ipv4_or_cidr() {
  s="$1"
  echo "$s" | awk '
    /^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+(\/[0-9]+)?$/ {
      split($0, p, "/");
      n = split(p[1], o, ".");
      if (n != 4) exit 1;
      for (i = 1; i <= 4; i++) if (o[i] < 0 || o[i] > 255) exit 1;
      if (length(p[2]) > 0 && (p[2] < 8 || p[2] > 32)) exit 1;
      exit 0;
    }
    { exit 1 }
  '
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
  if [ -d /opt/etc/usque ]; then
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
  [ -f /opt/d2k/config ] && cp -f /opt/d2k/config "$dest/d2k.config"
  [ -f /opt/etc/init.d/S97usque ] && cp -f /opt/etc/init.d/S97usque "$dest/S97usque" && chmod 700 "$dest/S97usque" 2>/dev/null || true
  [ -f /opt/etc/fsr/lighttpd.conf ] && cp -f /opt/etc/fsr/lighttpd.conf "$dest/lighttpd.conf" && chmod 600 "$dest/lighttpd.conf" 2>/dev/null || true
  # Record S80lighttpd executable state before any modification
  if [ -x /opt/etc/init.d/S80lighttpd ]; then
    echo "1" > "$dest/s80lighttpd.was_exec"
  else
    echo "0" > "$dest/s80lighttpd.was_exec"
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

fsr_detect_ext_dns() {
  if command -v ndmc >/dev/null 2>&1; then
    _ip="$(ndmc -c 'show dns-proxy' 2>/dev/null | awk '/^dns_server[ \t]*=/ { print $3; exit }' | tr -d '\r\n')"
    if [ -n "$_ip" ] && fsr_valid_ipv4_or_cidr "$_ip"; then
      case "$_ip" in 127.*|0.*) ;; *) echo "$_ip"; return ;; esac
    fi
  fi
  if [ -f /opt/etc/ndm/netfilter.d/000-cadena-dns-first.sh ]; then
    _ip="$(grep -oE '[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+' /opt/etc/ndm/netfilter.d/000-cadena-dns-first.sh | head -n 1 || true)"
    [ -n "$_ip" ] && { echo "$_ip"; return; }
  fi
  echo ""
}

fsr_list_lan_devices_tsv() {
  if command -v ndmc >/dev/null 2>&1; then
    ndmc -c 'show ip hotspot' 2>/dev/null | awk '
      function flush() {
        if (ip ~ /^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$/ && ip != "0.0.0.0") {
          nm = (name != "" ? name : (hname != "" ? hname : ip));
          gsub(/\t/, " ", nm);
          printf "%s\t%s\t%s\t%d\n", ip, nm, mac, (act == "yes" ? 1 : 0);
        }
        ip=""; mac=""; name=""; hname=""; act=""; in_iface=0;
      }
      /^[ \t]*host:[ \t]*$/ { flush(); next }
      /^[ \t]*interface:[ \t]*$/ { in_iface=1; next }
      /^[ \t]*dhcp:[ \t]*$/ { in_iface=0; next }
      /^[ \t]*registered:[ \t]*/ { in_iface=0; next }
      /^[ \t]*ip:[ \t]*/ { if (!in_iface) { sub(/^[ \t]*ip:[ \t]*/, ""); sub(/\r$/, ""); ip=$0; } next }
      /^[ \t]*mac:[ \t]*/ { if (!in_iface) { sub(/^[ \t]*mac:[ \t]*/, ""); sub(/\r$/, ""); mac=$0; } next }
      /^[ \t]*hostname:[ \t]*/ { if (!in_iface) { sub(/^[ \t]*hostname:[ \t]*/, ""); sub(/\r$/, ""); hname=$0; } next }
      /^[ \t]*name:[ \t]*/ {
        if (!in_iface && name == "") { sub(/^[ \t]*name:[ \t]*/, ""); sub(/\r$/, ""); name=$0; }
        next
      }
      /^[ \t]*active:[ \t]*/ { sub(/^[ \t]*active:[ \t]*/, ""); sub(/\r$/, ""); act=$0; next }
      END { flush(); }
    '
  else
    ip -4 neigh show dev "${LAN_IFACE:-br0}" 2>/dev/null | awk '
      $1 ~ /^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$/ {
        act = ($NF == "REACHABLE" || $NF == "DELAY" || $NF == "PROBE") ? 1 : 0;
        printf "%s\t%s\t%s\t%d\n", $1, $1, ($5 != "" ? $5 : ""), act;
      }
    '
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
