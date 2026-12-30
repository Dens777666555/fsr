#!/bin/sh
# Only sourced by smartdns-sync. Keep these rules independent of WARP, its
# route table and fw4. A fresh receipt identifies one activation, not a name.
DNS_RULES="$FSR_RUN/dns.rules"
DNS_ACTIVE="$FSR_RUN/dns.active"
DNS_BACKUP="$FSR_ETC/dnsmasq.before-lan"
DNS_WATCH="$FSR_RUN/dns.watch"

dns_lan_address() (
  fsr_valid_ifname "$LAN_IFACE" || exit 1
  case "$LAN_IFACE" in lo|wan|wan[0-9]*|pppoe-wan|"$USQUE_IFACE"|opera0) exit 1 ;; esac
  addr="$(fsr_detect_lan_ip "$LAN_IFACE")"
  case "$addr" in ''|*/*|0.*|127.*|255.*) exit 1 ;; esac
  fsr_valid_ipv4_or_cidr "$addr" && printf '%s\n' "$addr"
)

dns_exclusions() (
  list="$FSR_PRESETS/exclude_clients.list"
  [ ! -L "$list" ] || exit 1
  [ -e "$list" ] || exit 0
  [ -f "$list" ] && [ -r "$list" ] || exit 1
  fsr_clean_list "$list" | awk '
    !seen[$0]++ {
      n=split($0,net,"/")
      if (n>2 || (n==2 && (net[2]!~/^[1-9][0-9]*$/ || net[2]+0<8 || net[2]+0>32))) exit 1
      if (split(net[1],oct,".")!=4) exit 1
      for (i=1;i<=4;i++) if (oct[i]!~/^(0|[1-9][0-9]*)$/ || length(oct[i])>3 || oct[i]+0>255) exit 1
      print
    }'
)

dns_receipt() {
  [ -f "$DNS_RULES" ] && [ ! -L "$DNS_RULES" ] &&
    read -r backend dev addr port tag < "$DNS_RULES" &&
    [ "$backend" = "$FSR_PLATFORM" ] && fsr_valid_ifname "$dev" &&
    fsr_valid_port "$port" || return 1
  case "$tag" in fsr-dns-??????) ;; *) return 1 ;; esac
  case "$tag" in *[!a-zA-Z0-9-]*) return 1 ;; esac
}

dns_ipt_rule() {
  op="$1"; chain="$2"; shift 2
  case "$op" in
    add)
      if [ "$chain" = PREROUTING ]; then
        iptables -t nat -I "$chain" 1 "$@"
      else
        iptables -t nat -A "$chain" "$@"
      fi ;;
    check) iptables -t nat -C "$chain" "$@" 2>/dev/null ;;
    del)
      if iptables -t nat -C "$chain" "$@" 2>/dev/null; then
        iptables -t nat -D "$chain" "$@"
      else
        [ "$?" = 1 ]
      fi ;;
  esac
}

dns_ipt_jump() {
  for proto in udp tcp; do
    dns_ipt_rule "$1" PREROUTING -i "$dev" -p "$proto" --dport 53 \
      -m comment --comment "$tag" -j FSR_DNS || return 1
  done
}

dns_ipt_chain() (
  # Exclusions come before REDIRECT. Use the saved list for removal even
  # when the address, port or current list has changed.
  {
    read -r header || exit 1
    while read -r src; do
      fsr_valid_ipv4_or_cidr "$src" || exit 1
      dns_ipt_rule "$1" FSR_DNS -s "$src" -m comment --comment "$tag" -j RETURN || exit 1
    done
  } < "$DNS_RULES"
  for proto in udp tcp; do
    dns_ipt_rule "$1" FSR_DNS -p "$proto" --dport 53 \
      -m comment --comment "$tag" -j REDIRECT --to-ports "$port" || exit 1
  done
)

dns_nft_create() {
  {
    echo 'create table inet fsr_dns'
    echo 'add chain inet fsr_dns lan_dns { type nat hook prerouting priority dstnat - 5; policy accept; }'
    for src in $excluded; do
      printf 'add rule inet fsr_dns lan_dns iifname "%s" ip saddr %s return comment "%s"\n' "$dev" "$src" "$tag"
    done
    for proto in udp tcp; do
      printf 'add rule inet fsr_dns lan_dns iifname "%s" meta nfproto ipv4 %s dport 53 redirect to :%s comment "%s"\n' \
        "$dev" "$proto" "$port" "$tag"
    done
  } | nft -f -
}

# Refuse a replacement table, including one with extra rules from another
# application. No counters in our table, so its canonical text is stable.
dns_nft_digest() {
  listing="$(nft -n list table inet fsr_dns 2>/dev/null)" || return 1
  case "$listing" in *"comment \"$tag\""*) ;; *) return 1 ;; esac
  printf '%s\n' "$listing" | sha256sum
}

# If an operator added a rule, keep the table and remove only the rules
# bearing this activation's token. In particular, do not leave a redirect
# pointing at an unresponsive resolver just because the table has changed.
dns_nft_withdraw() (
  rules="$(nft -a -n list chain inet fsr_dns lan_dns)" || exit 1
  deletes="$(printf '%s\n' "$rules" | awk -v marker="\"$tag\"" '
    NF>=5 && $(NF-4)=="comment" && $(NF-3)==marker &&
      $(NF-2)=="#" && $(NF-1)=="handle" && $NF~/^[0-9]+$/ {
        print "delete rule inet fsr_dns lan_dns handle " $NF
      }')" || exit 1
  [ -n "$deletes" ] && printf '%s\n' "$deletes" | nft -f - || exit 1
  left="$(nft -n list chain inet fsr_dns lan_dns)" || exit 1
  case "$left" in *"comment \"$tag\""*) exit 1 ;; esac
)

dns_ipt_digest() {
  listing="$(iptables -t nat -S FSR_DNS 2>/dev/null)" || return 1
  case "$listing" in *"$tag"*) ;; *) return 1 ;; esac
  printf '%s\n' "$listing" | sha256sum
}

dns_fw_current() (
  dns_receipt && [ "$dev" = "$LAN_IFACE" ] && [ "$port" = "$SD_PORT" ] &&
    [ "$addr" = "$SD_ADDR" ] || exit 1
  excluded="$(dns_exclusions)" && [ "$excluded" = "$(sed '1d' "$DNS_RULES")" ] || exit 1
  if [ "$backend" = openwrt ]; then
    digest="$(dns_nft_digest)" || exit 1
  else
    # Check the entire chain once, independent of the exclusion count.
    dns_ipt_jump check && digest="$(dns_ipt_digest)" || exit 1
  fi
  [ "$digest" = "$(cat "$DNS_RULES.sha256" 2>/dev/null)" ]
)

dns_fw_down() (
  [ ! -L "$DNS_RULES" ] || exit 1
  [ -e "$DNS_RULES" ] || exit 0
  dns_receipt || exit 1
  if [ "$backend" = openwrt ]; then
    tables="$(nft list tables)" || exit 1
    if printf '%s\n' "$tables" | grep -qx 'table inet fsr_dns'; then
      digest="$(dns_nft_digest)" || exit 1
      if [ -e "$DNS_RULES.sha256" ] && [ "$digest" != "$(cat "$DNS_RULES.sha256")" ]; then
        dns_nft_withdraw || exit 1
      else
        nft delete table inet fsr_dns || exit 1
      fi
    fi
  else
    chains="$(iptables -t nat -S)" || exit 1
    if printf '%s\n' "$chains" | grep -qx -- '-N FSR_DNS'; then
      dns_ipt_jump del || exit 1
      if printf '%s\n' "$chains" | grep -F -- '-A FSR_DNS ' | grep -Fq "$tag"; then
        dns_ipt_chain del || exit 1
        rest="$(iptables -t nat -S FSR_DNS)" || exit 1
        if ! printf '%s\n' "$rest" | grep -q '^-A '; then iptables -t nat -X FSR_DNS || exit 1; fi
      fi
    fi
  fi
  rm -f "$DNS_RULES" "$DNS_RULES.sha256"
)

dns_fw_up() (
  umask 077
  [ ! -e "$DNS_RULES" ] && [ ! -L "$DNS_RULES" ] && [ ! -L "$DNS_RULES.sha256" ] || exit 1
  excluded="$(dns_exclusions)" || exit 1
  file="$(mktemp "$FSR_RUN/dns-rule.XXXXXX")" || exit 1
  trap 'rm -f "$file"' 0
  tag="fsr-dns-${file##*.}"
  dev="$LAN_IFACE"; port="$SD_PORT"
  printf '%s %s %s %s %s\n' "$FSR_PLATFORM" "$dev" "$SD_ADDR" "$port" "$tag" > "$file" || exit 1
  if [ -n "$excluded" ]; then printf '%s\n' "$excluded" >> "$file" || exit 1; fi
  if [ "$FSR_PLATFORM" = openwrt ]; then
    # create, never add/flush an existing table.
    mv "$file" "$DNS_RULES" || exit 1
    if ! dns_nft_create; then rm -f "$DNS_RULES"; exit 1; fi
    digest="$(dns_nft_digest)" || exit 1
  else
    iptables -t nat -N FSR_DNS || exit 1
    if ! mv "$file" "$DNS_RULES" || ! dns_ipt_chain add; then
      # A missing xt_comment/REDIRECT can leave an empty, newly created chain.
      if iptables -t nat -X FSR_DNS 2>/dev/null; then rm -f "$DNS_RULES"; fi
      exit 1
    fi
    digest="$(dns_ipt_digest)" && dns_ipt_jump add || exit 1
  fi
  printf '%s\n' "$digest" > "$file" && mv "$file" "$DNS_RULES.sha256"
)

dns_local_enabled() {
  [ "$SMARTDNS_MODE" = local ] && [ "$MOD_SMARTDNS" = 1 ]
}

dns_managed() {
  [ -e "$DNS_RULES" ] || [ -e "$DNS_ACTIVE" ] ||
    { [ "$FSR_PLATFORM" = openwrt ] && [ -e "$DNS_BACKUP" ]; }
}

# Reclaim dns.lock without racing a live holder: each holder owns only its own
# owner.<pid> marker, so removing a dead PID's marker and rmdir() can never
# strip or delete a newly acquired lock belonging to another live PID.
dns_lock_reclaim() (
  set +f
  _lock="$1"
  [ -d "$_lock" ] && [ ! -L "$_lock" ] || exit 1
  _found=0
  for _marker in "$_lock"/owner.*; do
    [ -e "$_marker" ] || [ -L "$_marker" ] || continue
    _found=1
    if [ -L "$_marker" ] || [ ! -f "$_marker" ]; then exit 1; fi
    _lpid="${_marker##*/owner.}"
    case "$_lpid" in
      ''|*[!0-9]*) exit 1 ;;
    esac
    # Never reclaim while the recorded holder PID is still alive.
    if kill -0 "$_lpid" 2>/dev/null; then exit 1; fi
    rm -f "$_marker" 2>/dev/null || :
  done
  if [ "$_found" = 0 ]; then
    # Brief grace window in case a live holder just ran mkdir and has not
    # created owner.<pid> yet. rmdir fails safely if a marker appeared.
    sleep 1
    for _marker in "$_lock"/owner.*; do
      [ -e "$_marker" ] || [ -L "$_marker" ] || continue
      exit 1
    done
  fi
  if rmdir "$_lock" 2>/dev/null; then
    fsr_log "SmartDNS: reclaimed stale dns.lock"
    exit 0
  fi
  exit 1
)

# Hold the shared FSR lock for every activation/reconfiguration. This
# shorter interlock also serializes emergency withdrawal with a DNS change.
dns_serial() (
  umask 077
  # Keep a stable inode for flock. The directory also interlocks with
  # older helpers and images where flock is missing or just installed.
  if command -v flock >/dev/null 2>&1; then
    _gate="$FSR_RUN/dns.flock"
    [ ! -L "$_gate" ] && { [ ! -e "$_gate" ] || [ -f "$_gate" ]; } || exit 1
    exec 9>>"$_gate"
    flock -n 9 || exit 1
  fi
  lock="$FSR_RUN/dns.lock"
  if ! mkdir "$lock" 2>/dev/null; then
    dns_lock_reclaim "$lock" && mkdir "$lock" 2>/dev/null || exit 1
  fi
  _self="$(sh -c 'echo $PPID' 2>/dev/null || echo "$$")"
  _marker="$lock/owner.$_self"
  trap 'rm -f "$_marker" 2>/dev/null || :; rmdir "$lock" 2>/dev/null || :' 0
  trap 'exit 1' HUP INT TERM
  : > "$_marker" || exit 1
  # Do not pass the reservation to the daemon started by this operation.
  "$@" 9>&-
)

dns_down() {
  rc=0
  rm -f "$DNS_ACTIVE" || rc=1
  dns_fw_down || rc=1
  if [ "$FSR_PLATFORM" = openwrt ] && [ -e "$DNS_BACKUP" ]; then
    dnsmasq_sync down || rc=1
  fi
  if [ "$rc" != 0 ]; then
    fsr_log "SmartDNS: LAN DNS recovery incomplete, keeping state for retry"
  fi
  return "$rc"
}

dns_healthy() {
  for _delay in 1 2 4 0; do
    [ -n "$SD_ADDR" ] && [ "$(fsr_smartdns_state "$SD_ADDR")" = owned ] || return 1
    fsr_smartdns_answer && return 0
    # SmartDNS 43 may bind before it resolves the DoH upstreams. Allow
    # bootstrap time only at startup, while LAN still uses the system DNS.
    [ "${1:-}" = startup ] && [ "${SMARTDNS_DOH_ENABLED:-0}" = 1 ] &&
      [ "$_delay" -gt 0 ] && ! dns_managed || return 1
    sleep "$_delay"
  done
  return 1
}

dns_ready() {
  [ -f "$DNS_ACTIVE" ] && [ ! -L "$DNS_ACTIVE" ] &&
    [ "$(cat "$DNS_ACTIVE")" = "$(cat "$SD_PID") $SD_PORT $LAN_IFACE $SD_ADDR" ] &&
    { [ "$FSR_PLATFORM" != openwrt ] || [ -s "$DNS_BACKUP" ]; } &&
    dns_fw_current
}

dns_publish() (
  if [ "$FSR_PLATFORM" = openwrt ]; then dnsmasq_sync up || exit 1; fi
  # Recheck the listeners after any slow firewall or dnsmasq operation.
  [ "$(fsr_smartdns_state "$SD_ADDR")" = owned ] || exit 1
  tmp="$(mktemp "$FSR_RUN/dns-status.XXXXXX")" || exit 1
  trap 'rm -f "$tmp"' 0
  printf '%s %s %s %s\n' "$(cat "$SD_PID")" "$SD_PORT" "$LAN_IFACE" "$SD_ADDR" > "$tmp" &&
    mv -f "$tmp" "$DNS_ACTIVE"
)

dns_up() {
  dns_local_enabled && fsr_in_operation || return 1
  if ! dns_healthy "${1:-}"; then
    dns_down || return 1
    fsr_log "SmartDNS: LAN DNS bypassed, listeners or DNS answer unavailable"
    return 1
  fi
  if dns_ready; then return 0; fi
  # A firewall reload can remove just the NAT rules. Keep the original
  # dnsmasq snapshot in that case and do not commit the same UCI data twice.
  rm -f "$DNS_ACTIVE" || return 1
  if dns_fw_down && dns_fw_up && dns_publish; then
    fsr_log "SmartDNS: LAN DNS active on $LAN_IFACE, port $SD_PORT"
    return 0
  fi
  dns_down || return 1
  fsr_log "SmartDNS: failed to activate LAN DNS, original DNS retained"
  return 1
}
