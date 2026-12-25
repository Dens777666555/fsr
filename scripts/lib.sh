#!/bin/sh
# FSR common shell library (POSIX / BusyBox ash)
PATH=/opt/sbin:/opt/bin:/usr/sbin:/usr/bin:/sbin:/bin
export PATH

FSR_ETC="${FSR_ETC:-/opt/etc/fsr}"
FSR_CONF="${FSR_CONF:-$FSR_ETC/fsr.conf}"
FSR_PRESETS="${FSR_PRESETS:-$FSR_ETC/presets}"
FSR_BACKUP="${FSR_BACKUP:-$FSR_ETC/backup}"
FSR_SHARE="${FSR_SHARE:-/opt/share/fsr}"
FSR_SCRIPTS="${FSR_SCRIPTS:-$FSR_SHARE/scripts}"
FSR_WWW="${FSR_WWW:-$FSR_SHARE/www}"
FSR_LOG="${FSR_LOG:-/tmp/fsr.log}"
FSR_PID="${FSR_PID:-/opt/var/run/fsr-lighttpd.pid}"

fsr_load_conf() {
  # Defaults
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
  SMARTDNS_PORT="5353"
  FSR_LOG_VERBOSE="0"
  WARP_AUTO_FAILOVER="0"
  WARP_WATCHDOG="1"
  USQUE_TRANSPORT="auto"
  GOMEMLIMIT_MB="16"
  if [ -f "$FSR_CONF" ]; then
    # shellcheck disable=SC1090
    . "$FSR_CONF"
  fi
}

fsr_set_conf() {
  key="$1"
  val="$2"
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
  mv "$tmp" "$FSR_CONF"
}

fsr_log() {
  msg="$1"
  ts="$(date '+%H:%M:%S' 2>/dev/null || echo '00:00:00')"
  line="$ts [fsr] $msg"
  printf '%s\n' "$line" >> "$FSR_LOG"
  # Ring buffer: keep last 200 lines
  if [ -f "$FSR_LOG" ]; then
    cnt="$(wc -l < "$FSR_LOG" 2>/dev/null || echo 0)"
    if [ "$cnt" -gt 220 ]; then
      tail -n 200 "$FSR_LOG" > "$FSR_LOG.tmp.$$" && mv "$FSR_LOG.tmp.$$" "$FSR_LOG"
    fi
  fi
}

fsr_detect_lan_ip() {
  iface="${1:-br0}"
  ip -4 addr show "$iface" 2>/dev/null | awk '/inet / { sub(/\/.*/, "", $2); print $2; exit }'
}

fsr_detect_arch() {
  # Prefer Entware opkg architecture first (reliably distinguishes mipsel/mipsle from big-endian mips!)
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
  mkdir -p "$dest"
  [ -f "$FSR_CONF" ] && cp -f "$FSR_CONF" "$dest/fsr.conf"
  if [ -d "$FSR_PRESETS" ]; then
    mkdir -p "$dest/presets"
    cp -f "$FSR_PRESETS"/*.list "$dest/presets/" 2>/dev/null || true
  fi
  if [ -d /opt/etc/usque ]; then
    mkdir -p "$dest/usque"
    for f in /opt/etc/usque/config.json /opt/etc/usque/routes.sh /opt/etc/usque/on-connect.sh /opt/etc/usque/on-disconnect.sh; do
      [ -f "$f" ] && cp -f "$f" "$dest/usque/"
    done
  fi
  if [ -d /opt/etc/smartdns ]; then
    mkdir -p "$dest/smartdns"
    cp -f /opt/etc/smartdns/*.conf "$dest/smartdns/" 2>/dev/null || true
  fi
  [ -f /opt/d2k/config ] && cp -f /opt/d2k/config "$dest/d2k.config"
  printf 'TS=%s\nLABEL=%s\nREASON=%s\n' "$(date '+%Y-%m-%d %H:%M:%S' 2>/dev/null || echo '')" "$label" "$reason" > "$dest/meta.txt"
  rm -f "$FSR_BACKUP/latest"
  ln -s "$dest" "$FSR_BACKUP/latest" 2>/dev/null || printf '%s\n' "$dest" > "$FSR_BACKUP/latest.path"
  # Prune auto-checkpoints beyond last 8 (never delete initial)
  _cnt=0
  for _d in $(ls -1dt "$FSR_BACKUP"/auto-* 2>/dev/null); do
    _cnt=$((_cnt + 1))
    [ "$_cnt" -gt 8 ] && rm -rf "$_d" 2>/dev/null || true
  done
  fsr_log "backup created: $label ($reason)"
  echo "$dest"
}

fsr_auto_checkpoint() {
  reason="${1:-Авто-точка}"
  lbl="auto-$(date '+%Y%m%d-%H%M%S')"
  fsr_backup_create "$lbl" "$reason" >/dev/null 2>&1 || true
}

fsr_detect_ext_dns() {
  # 1. Keenetic dns-proxy config
  if command -v ndmc >/dev/null 2>&1; then
    _ip="$(ndmc -c 'show dns-proxy' 2>/dev/null | awk '/^dns_server[ \t]*=/ { print $3; exit }' | tr -d '\r\n')"
    if [ -n "$_ip" ] && fsr_valid_ipv4_or_cidr "$_ip"; then
      case "$_ip" in 127.*|0.*) ;; *) echo "$_ip"; return ;; esac
    fi
  fi
  # 2. Legacy custom netfilter redirect script
  if [ -f /opt/etc/ndm/netfilter.d/000-cadena-dns-first.sh ]; then
    _ip="$(grep -oE '[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+' /opt/etc/ndm/netfilter.d/000-cadena-dns-first.sh | head -n 1 || true)"
    [ -n "$_ip" ] && { echo "$_ip"; return; }
  fi
  echo ""
}

fsr_list_lan_devices_tsv() {
  # Outputs: ip<TAB>name<TAB>mac<TAB>active(1|0)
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
