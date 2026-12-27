#!/bin/sh
# FSR platform adapter. The optional root only affects discovery (fixture trees).
fsr_detect_platform() {
  if [ -f "${1:-}/etc/openwrt_release" ]; then
    printf '%s\n' openwrt
  elif [ -x "${1:-}/opt/bin/opkg" ]; then
    printf '%s\n' keenetic_entware
  else
    printf '%s\n' unknown
  fi
}

fsr_platform_init() {
  FSR_PLATFORM="${1:-$(fsr_detect_platform)}"
  case "$FSR_PLATFORM" in
    openwrt)
      PATH=/usr/sbin:/usr/bin:/sbin:/bin
      FSR_ETC="${FSR_ETC:-/etc/fsr}"
      FSR_SHARE="${FSR_SHARE:-/usr/share/fsr}"
      FSR_BIN="${FSR_BIN:-/usr/bin}"
      FSR_INIT=/etc/init.d/fsr
      FSR_LAN_DEFAULT=br-lan
      FSR_HTTPD=uhttpd
      FSR_USQUE_BIN="$FSR_SHARE/bin/usque"
      FSR_SBIN="$FSR_BIN"
      FSR_USQUE_DIR="$FSR_ETC/usque"
      FSR_DISK=/
      ;;
    *)
      PATH=/opt/sbin:/opt/bin:/usr/sbin:/usr/bin:/sbin:/bin
      FSR_ETC="${FSR_ETC:-/opt/etc/fsr}"
      FSR_SHARE="${FSR_SHARE:-/opt/share/fsr}"
      FSR_BIN="${FSR_BIN:-/opt/bin}"
      FSR_INIT=/opt/etc/init.d/S96fsr
      FSR_LAN_DEFAULT=br0
      FSR_HTTPD=lighttpd
      FSR_USQUE_BIN=/opt/sbin/usque
      FSR_SBIN=/opt/sbin
      FSR_USQUE_DIR=/opt/etc/usque
      FSR_DISK=/opt
      ;;
  esac
  export PATH
  FSR_PKG_MGR=opkg
  if [ "$FSR_PLATFORM" = openwrt ] &&
     { [ -x /usr/bin/apk ] || command -v apk >/dev/null 2>&1; }; then
    FSR_PKG_MGR=apk
  fi
  FSR_WWW="${FSR_WWW:-$FSR_SHARE/www}"
  FSR_SCRIPTS="${FSR_SCRIPTS:-$FSR_SHARE/scripts}"
  FSR_CONF="${FSR_CONF:-$FSR_ETC/fsr.conf}"
  FSR_PRESETS="${FSR_PRESETS:-$FSR_ETC/presets}"
  FSR_BACKUP="${FSR_BACKUP:-$FSR_ETC/backup}"
  FSR_RUN="${FSR_RUN:-/tmp/fsr-run}"
  FSR_LOG="${FSR_LOG:-/tmp/fsr.log}"
  if [ "$FSR_PLATFORM" = openwrt ]; then
    FSR_PID="${FSR_PID:-$FSR_RUN/uhttpd.pid}"
  else
    FSR_PID="${FSR_PID:-/opt/var/run/fsr-lighttpd.pid}"
  fi
}

# apk and opkg differ in both commands and output. All writes name exactly
# one package. In particular, an empty argument must never upgrade the OS.
fsr_pkg_name() {
  [ "$#" = 1 ] || return 1
  case "$1" in ''|-*|*[!a-zA-Z0-9+._-]*) return 1 ;; esac
}

fsr_pkg_update() {
  "$FSR_PKG_MGR" update
}

fsr_pkg_install() {
  fsr_pkg_name "$@" || return 1
  case "$FSR_PKG_MGR" in
    apk) apk add "$1" ;;
    opkg) opkg install "$1" ;;
    *) return 1 ;;
  esac
}

fsr_pkg_upgrade() {
  fsr_pkg_name "$@" || return 1
  "$FSR_PKG_MGR" upgrade "$1"
}

# Return 2 if the opkg database could not be read (important for the
# Entware HEV sample service, which must never be treated as newly installed).
fsr_pkg_installed() (
  fsr_pkg_name "$@" || exit 2
  if [ "$FSR_PKG_MGR" = apk ]; then
    apk info -e "$1" >/dev/null 2>&1
  else
    records="$(opkg list-installed "$1" 2>/dev/null)" || exit 2
    printf '%s\n' "$records" | awk -v name="$1" '$1==name {found=1} END {exit !found}'
  fi
)

fsr_pkg_version() (
  fsr_pkg_name "$@" || exit 1
  if [ "$FSR_PKG_MGR" = apk ]; then
    records="$(apk list --manifest "$1" 2>/dev/null)" || exit 1
    printf '%s\n' "$records" | awk -v name="$1" '
      $1==name && NF==2 {version=$2}
      END {if (version=="") exit 1; print version}'
  else
    # An opkg record can survive removal.
    records="$(opkg status "$1" 2>/dev/null)" || exit 1
    printf '%s\n' "$records" | awk '
      /^Status:/ {installed=($NF=="installed")}
      /^Version:/ {version=$2}
      END {if (!installed || version=="") exit 1; print version}'
  fi
)

# Empty output means up to date. Failure to read a feed is an error.
fsr_pkg_available() (
  fsr_pkg_name "$@" || exit 1
  if [ "$FSR_PKG_MGR" = apk ]; then
    records="$(apk list -u "$1" 2>/dev/null)" || exit 1
    printf '%s\n' "$records" | awk -v prefix="$1-" '
      index($1,prefix)==1 {
        v=substr($1,length(prefix)+1)
        if (v ~ /^[0-9]/) version=v
      }
      END {if (version!="") print version}'
  else
    records="$(opkg list-upgradable 2>/dev/null)" || exit 1
    printf '%s\n' "$records" | awk -v name="$1" '$1==name && NF>=5 {print $NF; exit}'
  fi
)

# An installation, a live sample and a controllable service are separate
# facts. Never execute a path supplied by live.json or by a request.
fsr_d2k_service() {
  if [ "$FSR_PLATFORM" = openwrt ]; then echo /etc/init.d/d2k
  else echo /opt/etc/init.d/S99d2k; fi
}

fsr_d2k_live() {
  [ -f /tmp/d2k/live.json ] && [ -r /tmp/d2k/live.json ] &&
    [ ! -L /tmp/d2k ] && [ ! -L /tmp/d2k/live.json ]
}

fsr_d2k_present() {
  [ -d /opt/d2k/ ] || fsr_d2k_live || {
    _d2k_init="$(fsr_d2k_service)"
    [ -f "$_d2k_init" ] && [ -x "$_d2k_init" ]
  }
}

fsr_d2k_controller() (
  svc="$(fsr_d2k_service)"
  [ -f "$svc" ] && [ -x "$svc" ] || exit 1
  # The upstream procd boot bridge delegates to S99d2k. Only the latter
  # exposes the engine, clear-found and update-install commands.
  if [ "$FSR_PLATFORM" = openwrt ] &&
     grep -Fxq '# D2K-owned OpenWrt boot bridge v1' "$svc"; then
    svc=/opt/etc/init.d/S99d2k
    [ -f "$svc" ] && [ -x "$svc" ] || exit 1
  fi
  printf '%s\n' "$svc"
)

# iproute2 returns an error for an empty, not-yet-created FIB. Other
# inspection failures must not be interpreted as an unused routing table.
fsr_table_routes() {
  _rt_out="$(LC_ALL=C ip route show table "$1" 2>&1)" || {
    case "$_rt_out" in *"FIB table does not exist"*) return 0 ;; esac
    return 1
  }
  printf '%s\n' "$_rt_out"
}

FSR_ROUTE_METRIC=19900

# During a reinstall only the exact entries recorded by routes-sync are ours.
# Discovery and a fresh route sync pass no ledger and require an empty table.
fsr_table_free() {
  case "$1" in 19[0-9]) ;; *) return 1 ;; esac
  _rt_routes="$(fsr_table_routes "$1")" || return 1
  _rt_ledger=/dev/null
  if [ -n "${3:-}" ] && [ -e "$3" ]; then
    [ -f "$3" ] && [ -r "$3" ] && [ ! -L "$3" ] || return 1
    _rt_ledger="$3"
  fi
  printf '%s\n%s\n' "$_rt_routes" "$2" |
    awk -v table="$1" -v metric="$FSR_ROUTE_METRIC" '
      FILENAME==ARGV[1] {
        if ($4!=table || NF!=4) next
        if ($1=="default" && $3==metric) dev=$2
        if ($1==1489 && $2=="opera0" && $3=="all") bound=1
        if ($1==1495 || $1==1500 || $1==1510) {
          sub(/\/32$/, "", $2); sub(/\/32$/, "", $3)
          owned[$1 ":",$2,$3]=1
        }
        next
      }
      NF==0 {next}
      $1 !~ /^[0-9]+:$/ {
        if (seen++ || $1!="default" || $2!="dev" || $3!=dev) exit 1
        for (i=4; i<NF; i++) if ($i=="metric" && $(i+1)==metric) next
        exit 1
      }
      {
        for (i=1; i<NF; i++) if (($i=="lookup" || $i=="table") && $(i+1)==table) {
          sub(/\/32$/, "", $3); sub(/\/32$/, "", $5)
          if (bound && NF==7 && $1=="1489:" && $2=="from" && $3=="all" && $4=="oif" && $5=="opera0" && i==6) {bound=0; next}
          if (NF!=7 || i!=6 || $2!="from" || $4!="to" || !owned[$1,$3,$5]) exit 1
          delete owned[$1,$3,$5]
        }
      }' "$_rt_ledger" -
}

fsr_choose_route_table() {
  _rt_rules="$(ip rule show 2>/dev/null)" || return 1
  for _rt in 199 198 197 196 195 194 193 192 191 190; do
    [ "$_rt" != "${1:-}" ] || continue
    if fsr_table_free "$_rt" "$_rt_rules"; then
      printf '%s\n' "$_rt"
      return 0
    fi
  done
  return 1
}

# A running FSR panel may keep its own port on an in-place install. An
# unrelated lighttpd/uhttpd or an unreadable socket inventory is a conflict.
fsr_panel_port_available() {
  case "$1" in ''|*[!0-9]*) return 1 ;; esac
  [ "$1" -gt 0 ] && [ "$1" -le 65535 ] || return 1
  if fsr_pid_running "$FSR_PID" panel; then return 0; fi
  if _sockets="$(netstat -lnt 2>/dev/null)" || _sockets="$(ss -lnt 2>/dev/null)"; then
    printf '%s\n' "$_sockets" | awk -v port="$1" '
      $1 ~ /^tcp/ || $1=="LISTEN" {
        localaddr=($2=="LISTEN" ? $5 : $4)
        sub(/^.*:/,"",localaddr)
        if (localaddr==port) exit 1
      }'
  else
    [ -r /proc/net/tcp ] || return 1
    for _tcp in /proc/net/tcp /proc/net/tcp6; do
      [ -r "$_tcp" ] || continue
      awk -v port="$(printf '%04X' "$1")" '
        $4=="0A" {split($2,a,":"); if (a[2]==port) exit 1}' "$_tcp" || return 1
    done
  fi
}

fsr_usque_owned() {
  case "$FSR_PLATFORM" in keenetic_entware|openwrt) ;; *) return 1 ;; esac
  [ -f "$FSR_ETC/usque.owned" ] && [ ! -L "$FSR_ETC/usque.owned" ] &&
    [ "$(cat "$FSR_ETC/usque.owned" 2>/dev/null)" = 'Managed by FSR' ] &&
    [ ! -e "$FSR_ETC/adopt" ] && [ ! -L "$FSR_ETC/adopt" ] &&
    [ ! -L "$FSR_USQUE_BIN" ] && [ ! -L "$FSR_USQUE_DIR" ] &&
    [ ! -L "$FSR_USQUE_DIR/config.json" ] || return 1
  if [ "$FSR_PLATFORM" = keenetic_entware ]; then
    [ ! -L /opt/etc/init.d/S97usque ] || return 1
    [ -e /opt/etc/init.d/S97usque ] || return 0
    [ -f /opt/etc/init.d/S97usque ] || return 1
    # Also recognize the exact launch paths of the pre-0.3.5 FSR wrapper
    # during migration. A standalone service must never be rewritten.
    grep -qx '# Managed by FSR' /opt/etc/init.d/S97usque 2>/dev/null ||
      { grep -Fq 'FSR_LIB=/opt/share/fsr/scripts/lib.sh' /opt/etc/init.d/S97usque &&
        grep -Fq -- '--on-connect /opt/etc/usque/on-connect.sh' /opt/etc/init.d/S97usque; }
  fi
}

fsr_usque_managed() {
  fsr_usque_owned && [ -f "$FSR_USQUE_BIN" ] && [ -x "$FSR_USQUE_BIN" ] &&
    [ -s "$FSR_USQUE_DIR/config.json" ] || return 1
  [ "$FSR_PLATFORM" = openwrt ] ||
    { [ -x /opt/etc/init.d/S97usque ] && grep -qx '# Managed by FSR' /opt/etc/init.d/S97usque; }
}

fsr_restart_usque() {
  fsr_usque_managed || return 1
  if [ "$FSR_PLATFORM" = openwrt ]; then
    "$FSR_INIT" restart_tunnel
  else
    /opt/etc/init.d/S97usque restart
  fi
}

fsr_valid_ifname() {
  case "$1" in ''|-*|*[!A-Za-z0-9_.-]*) return 1 ;; esac
  [ "${#1}" -le 15 ]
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

fsr_detect_lan_iface() {
  if [ "$FSR_PLATFORM" = openwrt ]; then
    _dev="$(uci -q get network.lan.device 2>/dev/null || true)"
    if fsr_valid_ifname "$_dev"; then
      printf '%s\n' "$_dev"
      return
    fi
  fi
  printf '%s\n' "$FSR_LAN_DEFAULT"
}

fsr_detect_lan_ip() {
  iface="${1:-${LAN_IFACE:-$FSR_LAN_DEFAULT}}"
  ip -4 addr show "$iface" 2>/dev/null | awk '/inet / { sub(/\/.*/, "", $2); print $2; exit }'
}

fsr_detect_lan_subnet() {
  iface="${1:-${LAN_IFACE:-$FSR_LAN_DEFAULT}}"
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

fsr_entware_dns() {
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

fsr_detect_ext_dns() {
  if [ "$FSR_PLATFORM" != openwrt ]; then
    fsr_entware_dns
    return
  fi
  # Prefer explicit upstream servers, then addresses learned from the WAN.
  # Never use the router's own loopback/dnsmasq as an external resolver.
  {
    uci -q get network.wan.dns 2>/dev/null || true
    uci -q get network.lan.dns 2>/dev/null || true
    for _resolv in "${1:-}/tmp/resolv.conf.d/resolv.conf.auto" "${1:-}/tmp/resolv.conf.auto"; do
      if [ -r "$_resolv" ]; then awk '$1 == "nameserver" {print $2}' "$_resolv"; fi
    done
  } | awk '{for (i=1;i<=NF;i++) print $i}' | while IFS= read -r _dns; do
    case "$_dns" in ''|127.*|0.*|*/*|*:*) continue ;; esac
    if fsr_valid_ipv4_or_cidr "$_dns"; then printf '%s\n' "$_dns"; break; fi
  done
}

fsr_entware_devices() {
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

fsr_list_lan_devices_tsv() {
  if [ "$FSR_PLATFORM" != openwrt ]; then
    fsr_entware_devices
    return
  fi
  # dnsmasq: expiry, MAC, IPv4, hostname, client id. Merge static clients
  # from the LAN neighbour table, keeping the lease hostname and current MAC.
  _leases="${1:-/tmp/dhcp.leases}"
  {
    if [ -r "$_leases" ]; then awk '{print "L", $0}' "$_leases"; fi
    ip -4 neigh show dev "${LAN_IFACE:-$FSR_LAN_DEFAULT}" 2>/dev/null | awk '{print "N", $0}'
  } | awk -v now="$(date +%s)" '
    function remember(ip) {
      if (!(ip in seen)) { seen[ip]=1; order[++n]=ip }
    }
    $1=="L" && ($2==0 || $2+0>now) && $4 ~ /^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$/ {
      remember($4); mac[$4]=$3; name[$4]=($5=="*" ? "" : $5); next
    }
    $1=="N" && $2 ~ /^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$/ && $NF!="FAILED" && $NF!="INCOMPLETE" {
      remember($2)
      for (i=3;i<NF;i++) if ($i=="lladdr") mac[$2]=$(i+1)
      active[$2]=($NF=="REACHABLE" || $NF=="DELAY" || $NF=="PROBE" || $NF=="PERMANENT")
    }
    END {
      for (i=1;i<=n;i++) {
        ip=order[i]
        printf "%s\t%s\t%s\t%d\n",ip,(name[ip]!="" ? name[ip] : ip),mac[ip],active[ip]+0
      }
    }'
}
