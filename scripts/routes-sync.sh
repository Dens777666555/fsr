#!/bin/sh
# FSR idempotent routes & firewall sync (Fail-Open safe, hardened v0.3)
PATH=/opt/sbin:/opt/bin:/usr/sbin:/usr/bin:/sbin:/bin
export PATH

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
. "${FSR_LIB:-$SCRIPT_DIR/lib.sh}"
# The usque callbacks can run inside a synchronous restart while the CLI
# or CGI holds update.lock. Defer to the actual link state after it exits.
EVENT="${1:-up}"
case "$EVENT" in
  connect|disconnect)
    if fsr_begin_operation; then
      if [ "$1" = connect ]; then set -- up; else set -- down; fi
    else
      (
        trap '' HUP
        tries=0
        while [ "$tries" -lt 120 ] && [ -x "$SCRIPT_DIR/routes-sync.sh" ]; do
          sleep 1
          tries=$((tries + 1))
          if [ ! -d "$FSR_RUN/update.lock" ] && [ ! -d "$FSR_RUN/updater.lock" ]; then
            "$SCRIPT_DIR/routes-sync.sh" reconcile && break
          fi
        done
      ) </dev/null >/dev/null 2>&1 &
      exit 0
    fi ;;
  reconcile) fsr_begin_operation || exit 1 ;;
  up|sync|down|fw) fsr_in_operation || fsr_begin_operation || exit 1 ;;
esac
fsr_load_conf

# The NDM hook can fire before WARP starts, or during WARP Fail-Open.
# A WARP disconnect does not disable an independent, healthy DNS service.
case "$EVENT" in
  fw|up|sync|reconcile)
    if [ -f "$FSR_RUN/dns.watch" ] || [ -f "$FSR_RUN/dns.rules" ]; then
      "$SCRIPT_DIR/smartdns-sync.sh" watch || fsr_log "routes-sync: LAN DNS not ready"
    fi ;;
esac

TABLE="${ROUTE_TABLE:-199}"
WARP="${USQUE_IFACE:-usque0}"
CURRENT="$(fsr_route_iface)"
IFACE="${2:-$CURRENT}"
# An explicit WARP target restores just the ordinary path on stop/recovery.
# Hooks and unqualified reloads must preserve a manual selection, even when
# S96fsr started Opera before S97usque acquired an address.
case "$EVENT" in
  connect|disconnect|reconcile) IFACE="$WARP" ;;
esac
case "$IFACE" in "$WARP"|opera0) ;; *) exit 1 ;; esac
[ "$WARP" != opera0 ] && [ "$#" -le 2 ] || exit 1
. "$SCRIPT_DIR/opera-proxy.sh"
case "${FSR_OPERA_WARP:-}" in 0|1) OPERA_VIA_WARP="$FSR_OPERA_WARP" ;; esac
DUAL=0
USE_OPERA=0
if [ "$EVENT" != down ]; then
  if [ -f "$FSR_RUN/opera-failopen" ]; then
    IFACE="$WARP"
  elif [ "$IFACE" = opera0 ] || { [ "$#" -lt 2 ] && { [ "$CURRENT" = opera0 ] || [ "$OPERA_ENABLED" = 1 ] || fsr_opera_split; }; }; then
    if fsr_opera_tun_up; then
      USE_OPERA=1
      IFACE=opera0
      if [ "$EVENT" = disconnect ]; then
        fsr_opera_service_clear || exit 1
      else
        case "${FSR_OPERA_SCOPE:-$OPERA_SCOPE}" in
          geo) if fsr_opera_warp_src >/dev/null; then DUAL=1; IFACE="$WARP"; fi ;;
          all) ;;
          *) exit 1 ;;
        esac
        fsr_opera_service_sync || exit 1
      fi
      case "$EVENT" in connect|disconnect|reconcile) set -- up ;; esac
    elif [ "$IFACE" = opera0 ]; then
      # Never claim an unrelated or HTTP-only process as a TUN.
      [ "$#" -lt 2 ] || exit 1
      IFACE="$WARP"
    fi
  fi
fi
LAN="${LAN_IFACE:-$FSR_LAN_DEFAULT}"
LAN_NET="${LAN_SUBNET:-$(fsr_detect_lan_subnet "$LAN")}"
QUIC_ADDRESSES=""

# fw4 remains authoritative. Never flush the ruleset or edit inet fw4.
# Rebuild our own table in one nft transaction, refusing a name collision.
nft_owned() {
  _table="$(nft list table inet fsr_masque 2>/dev/null)" || {
    _tables="$(nft list tables 2>/dev/null)" || return 2
    if printf '%s\n' "$_tables" | grep -qx 'table inet fsr_masque'; then return 2; fi
    return 1
  }
  printf '%s\n' "$_table" | grep -Fq 'comment "fsr-masque-forward"' || return 2
}

nft_up() {
  fsr_valid_ifname "$LAN" && fsr_valid_ifname "$IFACE" || return 1
  _delete=""
  if nft_owned; then
    _delete="delete table inet fsr_masque"
  elif [ "$?" != 1 ]; then
    fsr_log "nft: cannot verify ownership of inet fsr_masque"
    return 1
  fi
  {
    printf '%s\n' "$_delete" 'create table inet fsr_masque'
    echo 'add chain inet fsr_masque fsr_forward { type filter hook forward priority -5; policy accept; }'
    echo 'add chain inet fsr_masque fsr_nat { type nat hook postrouting priority srcnat - 1; policy accept; }'
    # QUIC bypass block first: drop UDP 443 to geo-resolved addresses so
    # Chrome falls back to TCP via opera0. Rebuilt with the table, so
    # nft_down / a rebuild without QUIC_ADDRESSES removes it cleanly.
    for _quic_addr in $QUIC_ADDRESSES; do
      printf 'add rule inet fsr_masque fsr_forward meta nfproto ipv4 iifname "%s" udp dport 443 ip daddr %s counter drop comment "fsr-quic-block"\n' "$LAN" "$_quic_addr"
    done
    set -- "$IFACE"
    if [ "$DUAL" = 1 ]; then set -- "$@" opera0; fi
    for _fw_iface do
      cat <<EOF
add rule inet fsr_masque fsr_forward meta nfproto ipv4 oifname "$_fw_iface" tcp flags & (syn | rst) == syn tcp option maxseg size set 1240
add rule inet fsr_masque fsr_forward meta nfproto ipv4 iifname "$LAN" oifname "$_fw_iface" counter accept comment "fsr-masque-forward"
add rule inet fsr_masque fsr_forward meta nfproto ipv4 iifname "$_fw_iface" oifname "$LAN" ct state established,related counter accept comment "fsr-masque-return"
add rule inet fsr_masque fsr_nat meta nfproto ipv4 oifname "$_fw_iface" counter masquerade comment "fsr-masque-nat"
EOF
    done
  } | nft -f -
}

nft_down() {
  if nft_owned; then
    nft delete table inet fsr_masque
  else
    [ "$?" = 1 ]
  fi
}

iface_is_up() {
  if [ "$IFACE" = opera0 ]; then
    fsr_opera_tun_up
  else
    fsr_warp_link_up "$IFACE"
  fi
}

fw_has_usque_forward() {
  iptables -C FORWARD -i "$LAN" -o "$IFACE" -m comment --comment "usque-masque" -j ACCEPT 2>/dev/null && return 0
  iptables -C FORWARD -i "$LAN" -o "$IFACE" -m comment --comment "fsr-masque" -j ACCEPT 2>/dev/null && return 0
  return 1
}

fw_up() {
  if [ "$FSR_PLATFORM" = openwrt ]; then nft_up; return $?; fi
  quic_block_up || return 1
  fw_up_iptables || return 1
  if [ "$DUAL" = 1 ]; then (IFACE=opera0; fw_up_iptables); fi
}

# Reversible QUIC block for iptables: ledger records only successful
# inserts, so fw_down removes exactly what was added, even if the
# geo cache has since changed or Opera has stopped.
quic_block_up() {
  _qled="$FSR_RUN/quic-block.applied"
  # Clear stale rules from previous sync before applying new set (also when empty).
  quic_block_down || return 1
  [ -n "$QUIC_ADDRESSES" ] || return 0
  (umask 077; [ -f "$_qled" ] || : > "$_qled") || return 1
  for _qa in $QUIC_ADDRESSES; do
    fsr_valid_ipv4_or_cidr "$_qa" || return 1
    if ! iptables -C FORWARD -i "$LAN" -p udp --dport 443 -d "$_qa" -m comment --comment "fsr-quic-block" -j DROP 2>/dev/null; then
      iptables -I FORWARD 1 -i "$LAN" -p udp --dport 443 -d "$_qa" -m comment --comment "fsr-quic-block" -j DROP 2>/dev/null || return 1
    fi
    grep -Fxq "$_qa" "$_qled" 2>/dev/null || printf '%s\n' "$_qa" >> "$_qled" || return 1
  done
}

quic_block_down() {
  _qled="$FSR_RUN/quic-block.applied"
  [ ! -L "$_qled" ] || return 1
  [ -e "$_qled" ] || return 0
  [ -f "$_qled" ] && [ -r "$_qled" ] || return 1
  while read -r _qa; do
    [ -n "$_qa" ] || continue
    fsr_valid_ipv4_or_cidr "$_qa" || return 1
    delete_fw_rule FORWARD filter -i "$LAN" -p udp --dport 443 -d "$_qa" -m comment --comment fsr-quic-block -j DROP || return 1
  done < "$_qled"
  rm -f "$_qled"
}

fw_up_iptables() {
  _fwe=0
  if ! fw_has_usque_forward; then
    iptables -I FORWARD 1 -i "$LAN" -o "$IFACE" -m comment --comment "fsr-masque" -j ACCEPT 2>/dev/null || _fwe=1
    iptables -I FORWARD 1 -i "$IFACE" -o "$LAN" -m state --state RELATED,ESTABLISHED -m comment --comment "fsr-masque" -j ACCEPT 2>/dev/null || _fwe=1
  fi
  if ! iptables -t mangle -C FORWARD -o "$IFACE" -p tcp --tcp-flags SYN,RST SYN -j TCPMSS --set-mss 1240 -m comment --comment "usque-masque" 2>/dev/null && \
     ! iptables -t mangle -C FORWARD -o "$IFACE" -p tcp --tcp-flags SYN,RST SYN -j TCPMSS --set-mss 1240 -m comment --comment "fsr-masque" 2>/dev/null; then
    iptables -t mangle -I FORWARD 1 -o "$IFACE" -p tcp --tcp-flags SYN,RST SYN -j TCPMSS --set-mss 1240 -m comment --comment "fsr-masque" 2>/dev/null || _fwe=1
  fi
  if ! iptables -t nat -C POSTROUTING -o "$IFACE" -m comment --comment "usque-masque" -j MASQUERADE 2>/dev/null && \
     ! iptables -t nat -C POSTROUTING -o "$IFACE" -m comment --comment "fsr-masque" -j MASQUERADE 2>/dev/null; then
    iptables -t nat -A POSTROUTING -o "$IFACE" -m comment --comment "fsr-masque" -j MASQUERADE 2>/dev/null || _fwe=1
  fi
  return "$_fwe"
}

# iptables -C returns 1 when the rule is absent. Failure to remove a
# positively identified FSR rule must reach the uninstaller.
delete_fw_rule() {
  _chain="$1"; _table="$2"; shift 2
  if iptables -t "$_table" -C "$_chain" "$@" 2>/dev/null; then
    iptables -t "$_table" -D "$_chain" "$@" 2>/dev/null
  else
    [ "$?" = 1 ]
  fi
}

fw_down_fsr_only() {
  if [ "$FSR_PLATFORM" = openwrt ]; then nft_down; return $?; fi
  quic_block_down || return 1
  delete_fw_rule FORWARD filter -i "$LAN" -o "$IFACE" -m comment --comment fsr-masque -j ACCEPT &&
    delete_fw_rule FORWARD filter -i "$IFACE" -o "$LAN" -m state --state RELATED,ESTABLISHED -m comment --comment fsr-masque -j ACCEPT &&
    delete_fw_rule FORWARD mangle -o "$IFACE" -p tcp --tcp-flags SYN,RST SYN -j TCPMSS --set-mss 1240 -m comment --comment fsr-masque &&
    delete_fw_rule POSTROUTING nat -o "$IFACE" -m comment --comment fsr-masque -j MASQUERADE
}

# Only successful adds enter this private ledger. It outlives edits to the
# presets and ROUTE_TABLE, unlike a reconstruction from the current config.
APPLIED="$FSR_RUN/routes.applied"
EXCL_STATE="$FSR_RUN/excl.applied"
METRIC="$FSR_ROUTE_METRIC"

rule_present() {
  printf '%s\n' "$RULES" | awk -v p="$1:" -v src="${2%/32}" -v dst="${3%/32}" -v t="$4" '
    $1==p && $2=="from" {
      sub(/\/32$/, "", $3)
      if ($3!=src) next
      if (NF==5 && dst=="all" && $4=="lookup" && $5==t) found=1
      sub(/\/32$/, "", $5)
      if (NF==7 && $4=="to" && $5==dst && $6=="lookup" && $7==t) found=1
    }
    END {exit !found}'
}

delete_rule() {
  case "$1:$4" in
    1489:19[0-9])
      # SO_BINDTODEVICE in probe_site, never an unbound local connection.
      [ "$2 $3" = "opera0 all" ] || return 1
      if printf '%s\n' "$RULES" | awk -v t="$4" '
        $1=="1489:" && $2=="from" && $3=="all" && $4=="oif" && $5=="opera0" {
          if (NF==7 && $6=="lookup" && $7==t) found=1
          if (NF==8 && $6=="[detached]" && $7=="lookup" && $8==t) found=1
        } END {exit !found}'; then
        ip rule del oif opera0 lookup "$4" priority 1489 || return 1
      fi
      return 0 ;;
    1490:main) [ "$3" = all ] || return 1 ;;
    1495:19[0-9]|1500:19[0-9]|1510:19[0-9]) fsr_valid_ipv4_or_cidr "$3" || return 1 ;;
    *) return 1 ;;
  esac
  fsr_valid_ipv4_or_cidr "$2" || return 1
  rule_present "$@" || return 0
  if [ "$3" = all ]; then
    ip rule del from "$2" lookup main priority 1490
  else
    ip rule del from "$2" to "$3" lookup "$4" priority "$1"
  fi
}

rules_flush_table() {
  fsr_warp_cli_running || rm -f "$FSR_RUN/usque-loc" || return 1
  [ ! -L "$APPLIED" ] && [ ! -L "$EXCL_STATE" ] || return 1
  [ -e "$APPLIED" ] || [ -e "$EXCL_STATE" ] || return 0
  RULES="$(ip rule show 2>/dev/null)" || return 1
  if [ -f "$EXCL_STATE" ]; then
    # Pre-0.3.5 recorded only the exclusions. Never infer them from a preset.
    while read -r _cip; do
      delete_rule 1490 "$_cip" all main || return 1
    done < "$EXCL_STATE"
    rm -f "$EXCL_STATE" || return 1
  fi
  [ -e "$APPLIED" ] || return 0
  [ -f "$APPLIED" ] && [ -r "$APPLIED" ] || return 1
  while read -r _prio _src _dst _id; do
    if [ "$_prio" = default ]; then
      case "$_id" in 19[0-9]) ;; *) return 1 ;; esac
      fsr_valid_ifname "$_src" && [ "$_dst" = "$METRIC" ] || return 1
      _routes="$(fsr_table_routes "$_id")" || return 1
      if printf '%s\n' "$_routes" | awk -v dev="$_src" -v metric="$METRIC" '
          $1=="default" && $2=="dev" && $3==dev {
            for (i=4; i<NF; i++) if ($i=="metric" && $(i+1)==metric) found=1
          } END {exit !found}'; then
        ip route del default dev "$_src" table "$_id" metric "$METRIC" || return 1
      fi
    else
      delete_rule "$_prio" "$_src" "$_dst" "$_id" || return 1
    fi
  done < "$APPLIED"
  rm -f "$APPLIED"
}

add_rule_if_missing() {
  fsr_valid_ipv4_or_cidr "$2" || return 0
  if [ "$1" = 1490 ]; then
    set -- 1490 "$2" all main
    rule_present "$@" && return 0
  else
    set -- "$1" "$LAN_NET" "$2" "${3:-$TABLE}"
  fi
  grep -Fqx "$*" "$APPLIED" && return 0
  if [ "$1" = 1490 ]; then
    ip rule add from "$2" lookup main priority 1490 || return 1
  else
    ip rule add from "$2" to "$3" lookup "$4" priority "$1" || return 1
  fi
  if ! printf '%s\n' "$*" >> "$APPLIED"; then
    RULES="$(ip rule show)" && delete_rule "$@"
    return 1
  fi
}

# Record only successful creations. The first line stays the primary path.
add_default() {
  fsr_table_free "$2" "$RULES" || return 1
  ip route add default dev "$1" table "$2" metric "$METRIC" || return 1
  if ! printf 'default %s %s %s\n' "$1" "$METRIC" "$2" >> "$APPLIED"; then
    ip route del default dev "$1" table "$2" metric "$METRIC"
    return 1
  fi
}

opera_rules() {
  _geo_table="$TABLE"
  if [ "$DUAL" = 1 ]; then
    _geo_table="$(fsr_choose_route_table "$TABLE")" || return 1
    add_default opera0 "$_geo_table" || return 1
  fi
  ip rule add oif opera0 lookup "$_geo_table" priority 1489 || return 1
  if ! printf '1489 opera0 all %s\n' "$_geo_table" >> "$APPLIED"; then
    ip rule del oif opera0 lookup "$_geo_table" priority 1489
    return 1
  fi
  # More specific than ordinary groups but below explicit LAN exclusions.
  for _geo_ip in $GEO_ADDRESSES; do
    add_rule_if_missing 1495 "$_geo_ip" "$_geo_table" || return 1
  done
}

sync_down() {
  if [ "$FSR_PLATFORM" != openwrt ] && fsr_opera_split; then
    (IFACE=opera0; fw_down_fsr_only) || return 1
  fi
  rules_flush_table && fw_down_fsr_only && rm -f "$FSR_RUN/active-tunnel"
}

sync_up() {
  set -f
  # Fail-Open check: interface must exist AND have UP flag
  if ! iface_is_up; then
    fsr_log "routes-sync: $IFACE is down"
    if [ "$IFACE" = "$CURRENT" ]; then
      sync_down || fsr_log "routes-sync: incomplete cleanup"
    fi
    set +f
    return 1
  fi

  fsr_ensure_run_dir || return 1
  GEO_ADDRESSES=""
  if [ "$USE_OPERA" = 1 ]; then
    # Read the merged last-good answers before touching the old rules.
    # Reapply all current address and endpoint exclusions on every sync.
    fsr_geo_refresh && GEO_ADDRESSES="$(fsr_geo_addresses)" || return 1
    # Only geo mode with opera0 up: block QUIC to the resolved addresses.
    if [ "${FSR_OPERA_SCOPE:-$OPERA_SCOPE}" = geo ] && fsr_opera_tun_up; then
      QUIC_ADDRESSES="$(fsr_quic_block_addresses)" || return 1
    fi
  fi
  if [ "$CURRENT" != "$IFACE" ] || { [ "$DUAL" = 0 ] && fsr_opera_split; }; then
    # Use the old interface to delete only our own exact firewall entries.
    (IFACE="$CURRENT"; sync_down) || return 1
  else
    rules_flush_table && rm -f "$FSR_RUN/active-tunnel" || return 1
  fi
  RULES="$(ip rule show 2>/dev/null)" || return 1
  (umask 077; : > "$APPLIED") || return 1
  if ! add_default "$IFACE" "$TABLE"; then
    fsr_log "routes-sync: table $TABLE is reserved or unavailable"
    rm -f "$APPLIED"
    return 1
  fi

  RULE_ERR=0
  if [ "$USE_OPERA" = 1 ] && ! opera_rules; then
    fsr_log "routes-sync: cannot install Opera policy"
    sync_down || fsr_log "routes-sync: incomplete cleanup"
    return 1
  fi
  for cip in $(fsr_clean_list "$FSR_PRESETS/exclude_clients.list"); do
    add_rule_if_missing 1490 "$cip" || RULE_ERR=1
  done

  # 2. YouTube + IPTV + Custom subnets
  if [ "$MOD_YOUTUBE_IPTV" = "1" ]; then
    for listfile in "$FSR_PRESETS/youtube.list" "$FSR_PRESETS/iptv.list" "$FSR_PRESETS/custom.list"; do
      for net in $(fsr_clean_list "$listfile"); do
        add_rule_if_missing 1500 "$net" || RULE_ERR=1
      done
    done
  fi

  # 3. Keep Telegram on the selected tunnel only for the usque backend.
  if [ "$MOD_TELEGRAM" = "1" ] && [ "$TG_BACKEND" = "usque" ]; then
    for net in $(fsr_clean_list "$FSR_PRESETS/telegram.list"); do
      add_rule_if_missing 1510 "$net" || RULE_ERR=1
    done
  fi

  fw_up || RULE_ERR=1
  if [ "$RULE_ERR" = 0 ]; then fsr_warp_state active-tunnel "$IFACE" || RULE_ERR=1; fi
  if [ "$RULE_ERR" != 0 ]; then
    sync_down || fsr_log "routes-sync: incomplete cleanup"
  fi
  fsr_log "routes-sync: table $TABLE via $IFACE (lan=$LAN_NET, tg_backend=$TG_BACKEND, err=$RULE_ERR)"
  set +f
  return "$RULE_ERR"
}

fsr_valid_ifname "$LAN" && fsr_valid_ifname "$IFACE" && fsr_valid_ipv4_or_cidr "$LAN_NET" || exit 1
case "$TABLE" in 19[0-9]) ;; *) exit 1 ;; esac

if [ "${1:-}" = reconcile ]; then
  if iface_is_up; then set -- up; else set -- down; fi
fi

# Connect callbacks and firewall reloads must not silently cancel Fail-Open.
# Only the watchdog can restore a verified working link while holding the lock.
if [ "$IFACE" = "$WARP" ] && [ -f "$FSR_RUN/usque-failopen" ] && [ "${FSR_WARP_RECOVER:-0}" != 1 ]; then
  case "${1:-up}" in up|sync|fw) set -- down "$WARP" ;; esac
fi
case "${1:-up}" in
  up|sync) sync_up ;;
  down)
    [ "$IFACE" = "$CURRENT" ] || exit 0
    sync_down || exit 1
    fsr_log "routes-sync: removed FSR routes via $IFACE from table $TABLE"
    ;;
  fw)
    if [ "$IFACE" = "$CURRENT" ] && iface_is_up; then
      if fsr_opera_tun_up && [ "${FSR_OPERA_SCOPE:-$OPERA_SCOPE}" = geo ]; then
        QUIC_ADDRESSES="$(fsr_quic_block_addresses)" || exit 1
      fi
      fw_up
    fi
    ;;
  *)
    echo "Usage: $0 {up|sync|down|fw} [$WARP|opera0]"
    exit 1
    ;;
esac
