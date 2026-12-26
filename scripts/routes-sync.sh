#!/bin/sh
# FSR idempotent routes & firewall sync (Fail-Open safe, hardened v0.3)
PATH=/opt/sbin:/opt/bin:/usr/sbin:/usr/bin:/sbin:/bin
export PATH

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
. "${FSR_LIB:-$SCRIPT_DIR/lib.sh}"
# The usque callbacks can run inside a synchronous restart while the CLI
# or CGI holds update.lock. Defer to the actual link state after it exits.
case "${1:-up}" in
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
esac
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
  fsr_warp_link_up "$IFACE"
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
    1490:main) [ "$3" = all ] || return 1 ;;
    1500:19[0-9]|1510:19[0-9]) fsr_valid_ipv4_or_cidr "$3" || return 1 ;;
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
  rm -f "$FSR_RUN/usque-loc" || return 1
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
    set -- "$1" "$LAN_NET" "$2" "$TABLE"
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

sync_up() {
  set -f
  # Fail-Open check: interface must exist AND have UP flag
  if ! iface_is_up; then
    fsr_log "routes-sync: $IFACE is down -> Fail-Open (removing FSR routes from table $TABLE)"
    rules_flush_table || fsr_log "routes-sync: incomplete cleanup"
    fw_down_fsr_only || fsr_log "routes-sync: firewall cleanup failed"
    set +f
    return 1
  fi

  fsr_ensure_run_dir && rules_flush_table || return 1
  RULES="$(ip rule show 2>/dev/null)" || return 1
  if ! fsr_table_free "$TABLE" "$RULES"; then
    fsr_log "routes-sync: table $TABLE is reserved or not readable"
    return 1
  fi
  (umask 077; : > "$APPLIED") || return 1
  ip route add default dev "$IFACE" table "$TABLE" metric "$METRIC" || return 1
  if ! printf 'default %s %s %s\n' "$IFACE" "$METRIC" "$TABLE" >> "$APPLIED"; then
    ip route del default dev "$IFACE" table "$TABLE" metric "$METRIC"
    return 1
  fi

  RULE_ERR=0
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

  # 3. Telegram subnets via usque0 (only when TG_BACKEND=usque)
  if [ "$MOD_TELEGRAM" = "1" ] && [ "$TG_BACKEND" = "usque" ]; then
    for net in $(fsr_clean_list "$FSR_PRESETS/telegram.list"); do
      add_rule_if_missing 1510 "$net" || RULE_ERR=1
    done
  fi

  fw_up || RULE_ERR=1
  if [ "$RULE_ERR" != 0 ]; then
    rules_flush_table || fsr_log "routes-sync: incomplete cleanup"
    fw_down_fsr_only || fsr_log "routes-sync: firewall cleanup failed"
  fi
  cnt="$(ip rule show 2>/dev/null | awk -v t="lookup $TABLE" 'index($0, t) > 0 { n++ } END { print n + 0 }')"
  fsr_log "routes-sync: table $TABLE synced ($cnt rules, lan=$LAN_NET, tg_backend=$TG_BACKEND, err=$RULE_ERR)"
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
if [ -f "$FSR_RUN/usque-failopen" ] && [ "${FSR_WARP_RECOVER:-0}" != 1 ]; then
  case "${1:-up}" in up|sync|fw) set -- down ;; esac
fi
case "${1:-up}" in
  up|sync) sync_up ;;
  down)
    rules_flush_table || exit 1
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
