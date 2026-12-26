#!/bin/sh
# FSR idempotent routes & firewall sync (Fail-Open safe, hardened v0.3)
PATH=/opt/sbin:/opt/bin:/usr/sbin:/usr/bin:/sbin:/bin
export PATH

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
. "${FSR_LIB:-$SCRIPT_DIR/lib.sh}"
fsr_load_conf

TABLE="${ROUTE_TABLE:-199}"
IFACE="${USQUE_IFACE:-usque0}"
LAN="${LAN_IFACE:-$FSR_LAN_DEFAULT}"
LAN_NET="${LAN_SUBNET:-$(fsr_detect_lan_subnet "$LAN")}"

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
  nft -f - <<EOF
$_delete
create table inet fsr_masque
add chain inet fsr_masque fsr_forward { type filter hook forward priority -5; policy accept; }
add rule inet fsr_masque fsr_forward meta nfproto ipv4 oifname "$IFACE" tcp flags & (syn | rst) == syn tcp option maxseg size set 1240
add rule inet fsr_masque fsr_forward meta nfproto ipv4 iifname "$LAN" oifname "$IFACE" counter accept comment "fsr-masque-forward"
add rule inet fsr_masque fsr_forward meta nfproto ipv4 iifname "$IFACE" oifname "$LAN" ct state established,related counter accept comment "fsr-masque-return"
add chain inet fsr_masque fsr_nat { type nat hook postrouting priority srcnat - 1; policy accept; }
add rule inet fsr_masque fsr_nat meta nfproto ipv4 oifname "$IFACE" counter masquerade comment "fsr-masque-nat"
EOF
}

nft_down() {
  if nft_owned; then
    nft delete table inet fsr_masque
  else
    [ "$?" = 1 ]
  fi
}

iface_is_up() {
  ip link show "$IFACE" 2>/dev/null | grep -q 'UP'
}

fw_has_usque_forward() {
  iptables -C FORWARD -i "$LAN" -o "$IFACE" -m comment --comment "usque-masque" -j ACCEPT 2>/dev/null && return 0
  iptables -C FORWARD -i "$LAN" -o "$IFACE" -m comment --comment "fsr-masque" -j ACCEPT 2>/dev/null && return 0
  return 1
}

fw_up() {
  if [ "$FSR_PLATFORM" = openwrt ]; then nft_up; return $?; fi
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

fw_down_fsr_only() {
  if [ "$FSR_PLATFORM" = openwrt ]; then nft_down; return $?; fi
  for tag in fsr-masque; do
    while iptables -D FORWARD -i "$LAN" -o "$IFACE" -m comment --comment "$tag" -j ACCEPT 2>/dev/null; do :; done
    while iptables -D FORWARD -i "$IFACE" -o "$LAN" -m state --state RELATED,ESTABLISHED -m comment --comment "$tag" -j ACCEPT 2>/dev/null; do :; done
    while iptables -t mangle -D FORWARD -o "$IFACE" -p tcp --tcp-flags SYN,RST SYN -j TCPMSS --set-mss 1240 -m comment --comment "$tag" 2>/dev/null; do :; done
    while iptables -t nat -D POSTROUTING -o "$IFACE" -m comment --comment "$tag" -j MASQUERADE 2>/dev/null; do :; done
  done
}

EXCL_STATE="$FSR_RUN/excl.applied"

clear_fsr_excl_rules() {
  fsr_ensure_run_dir
  # Remove ONLY FSR-managed priority 1490 rules (never touch foreign 1490 rules)
  for _ef in "$EXCL_STATE" "$FSR_PRESETS/exclude_clients.list"; do
    [ -r "$_ef" ] || continue
    for _cip in $(fsr_clean_list "$_ef"); do
      fsr_valid_ipv4_or_cidr "$_cip" || continue
      while ip rule del from "$_cip" lookup main priority 1490 2>/dev/null; do :; done
    done
  done
  rm -f "$EXCL_STATE"
}

rules_flush_table() {
  rm -f "$FSR_RUN/usque-loc"
  while ip rule del priority 1500 lookup "$TABLE" 2>/dev/null; do :; done
  while ip rule del priority 1510 lookup "$TABLE" 2>/dev/null; do :; done
  clear_fsr_excl_rules
  # FSR installs only this default route. An older restored configuration
  # can select a table that also contains routes installed by other services.
  ip route del default dev "$IFACE" table "$TABLE" 2>/dev/null || true
}

add_rule_if_missing() {
  prio="$1"
  to_net="$2"
  fsr_valid_ipv4_or_cidr "$to_net" || return 0
  if ! ip rule show | grep -Fq "from $LAN_NET to $to_net lookup $TABLE"; then
    ip rule add from "$LAN_NET" to "$to_net" lookup "$TABLE" priority "$prio" 2>/dev/null || return 1
  fi
  return 0
}

sync_up() {
  set -f
  # Fail-Open check: interface must exist AND have UP flag
  if ! iface_is_up; then
    fsr_log "routes-sync: $IFACE is down -> Fail-Open (removing FSR routes from table $TABLE)"
    rules_flush_table
    if [ "$FSR_PLATFORM" = openwrt ]; then nft_down || true; fi
    set +f
    return 1
  fi

  if ! ip route replace default dev "$IFACE" table "$TABLE" 2>/dev/null; then
    fsr_log "routes-sync: FAILED ip route replace default dev $IFACE table $TABLE"
    set +f
    return 1
  fi

  RULE_ERR=0
  # 1. Excluded clients (always direct via main table; touch ONLY FSR-managed IPs)
  clear_fsr_excl_rules
  : > "$EXCL_STATE"
  for cip in $(fsr_clean_list "$FSR_PRESETS/exclude_clients.list"); do
    fsr_valid_ipv4_or_cidr "$cip" || continue
    if ip rule add from "$cip" lookup main priority 1490 2>/dev/null; then
      printf '%s\n' "$cip" >> "$EXCL_STATE"
    else
      RULE_ERR=1
    fi
  done

  # Clear FSR-owned priorities 1500/1510 for clean rebuild
  while ip rule del priority 1500 lookup "$TABLE" 2>/dev/null; do :; done
  while ip rule del priority 1510 lookup "$TABLE" 2>/dev/null; do :; done

  # 2. YouTube + IPTV + Custom subnets
  if [ "$MOD_YOUTUBE_IPTV" = "1" ]; then
    for listfile in "$FSR_PRESETS/youtube.list" "$FSR_PRESETS/iptv.list" "$FSR_PRESETS/custom.list"; do
      for net in $(fsr_clean_list "$listfile"); do
        add_rule_if_missing 1500 "$net" || RULE_ERR=1
      done
    done
  fi

  # 3. Telegram subnets via usque0 (only when TG_BACKEND=usque)
  if [ "$MOD_TELEGRAM" = "1" ] && [ "$TG_BACKEND" = "usque" ]; then
    for net in $(fsr_clean_list "$FSR_PRESETS/telegram.list"); do
      add_rule_if_missing 1510 "$net" || RULE_ERR=1
    done
  fi

  fw_up || RULE_ERR=1
  if [ "$FSR_PLATFORM" = openwrt ] && [ "$RULE_ERR" != 0 ]; then
    rules_flush_table
    nft_down || true
  fi
  cnt="$(ip rule show 2>/dev/null | awk -v t="lookup $TABLE" 'index($0, t) > 0 { n++ } END { print n + 0 }')"
  fsr_log "routes-sync: table $TABLE synced ($cnt rules, lan=$LAN_NET, tg_backend=$TG_BACKEND, err=$RULE_ERR)"
  set +f
  return "$RULE_ERR"
}

if [ "$FSR_PLATFORM" = openwrt ]; then
  fsr_valid_ifname "$LAN" && fsr_valid_ifname "$IFACE" && fsr_valid_ipv4_or_cidr "$LAN_NET" || exit 1
  case "$TABLE" in ''|*[!0-9]*|0|25[345]) exit 1 ;; esac
fi

case "${1:-up}" in
  up|sync) sync_up ;;
  down)
    rules_flush_table
    fw_down_fsr_only || exit 1
    fsr_log "routes-sync: Fail-Open down (removed FSR routes from table $TABLE)"
    ;;
  fw)
    iface_is_up && fw_up
    ;;
  *)
    echo "Usage: $0 {up|sync|down|fw}"
    exit 1
    ;;
esac
