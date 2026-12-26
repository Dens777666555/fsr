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
      FSR_USQUE_DIR=/opt/etc/usque
      FSR_DISK=/opt
      ;;
  esac
  export PATH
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

# A policy rule may reference a table even when it has no routes yet.
# On Entware preserve the existing rule that a usque0 table may be adopted.
fsr_choose_route_table() {
  _rt_rules=""
  if [ "$FSR_PLATFORM" = openwrt ]; then
    _rt_rules="$(ip rule show 2>/dev/null)" || return 1
  fi
  for _rt in 199 198 197 196 195 194 193 192 191 190; do
    _rt_routes="$(ip route show table "$_rt" 2>/dev/null || true)"
    if [ -n "$_rt_routes" ]; then
      case "$FSR_PLATFORM:$_rt_routes" in
        keenetic_entware:*usque0*) ;;
        *) continue ;;
      esac
    fi
    if printf '%s\n' "$_rt_rules" | awk -v table="$_rt" '
      { for (i=1; i<NF; i++) if ($i=="lookup" && $(i+1)==table) used=1 }
      END { exit !used }'; then
      continue
    fi
    printf '%s\n' "$_rt"
    return 0
  done
  return 1
}

fsr_usque_managed() {
  if [ "$FSR_PLATFORM" = openwrt ]; then
    [ -x "$FSR_USQUE_BIN" ] && [ -s "$FSR_USQUE_DIR/config.json" ] &&
      [ ! -e "$FSR_ETC/adopt" ]
  else
    [ -x /opt/etc/init.d/S97usque ]
  fi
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
