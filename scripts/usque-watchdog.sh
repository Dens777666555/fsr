#!/bin/sh
# WARP watchdog. External WARP is observed only for FSR route failover.
PATH=/opt/sbin:/opt/bin:/usr/sbin:/usr/bin:/sbin:/bin
export PATH

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
if [ "${1:-}" = loop ]; then
  # No inherited update reservation. A slow WARP probe must not postpone
  # removal of a broken DNS redirect (nor run a second WARP probe).
  unset FSR_LOCK_RECEIPT FSR_SELF_UPDATE
  run="${FSR_RUN:-/tmp/fsr-run}"
  next=$(($(date +%s)+60))
  while :; do
    sleep 2
    if [ -f "$run/dns.watch" ] || [ -f "$run/dns.rules" ]; then
      "$SCRIPT_DIR/smartdns-sync.sh" watch || :
    fi
    now="$(date +%s)"
    if [ "$now" -ge "$next" ] || [ "$now" -lt "$((next-60))" ]; then
      next=$((now+60))
      "$SCRIPT_DIR/usque-watchdog.sh" minute </dev/null >/dev/null 2>&1 &
    fi
  done
fi
. "${FSR_LIB:-$SCRIPT_DIR/lib.sh}"
if [ -z "${1:-}" ] && { [ -f "$FSR_RUN/dns.watch" ] || [ -f "$FSR_RUN/dns.rules" ]; }; then
  "$SCRIPT_DIR/smartdns-sync.sh" watch || :
fi
fsr_begin_operation || exit 0
fsr_load_conf

# The update lock has been released. A legacy rollback would already have
# removed this directory together with the uncommitted panel.
if [ "$FSR_PLATFORM" = openwrt ] && [ -d "$FSR_SHARE/luci/pending" ]; then
  . "$SCRIPT_DIR/luci.sh"
  if fsr_luci_sync "$FSR_PORT"; then
    rmdir "$FSR_SHARE/luci/pending"
  else
    fsr_log "LuCI: failed to publish menu after legacy upgrade"
  fi
fi

# The minute tick also serves active geo lists, even with WARP recovery off.
geo_only=0
if [ "${WARP_WATCHDOG:-1}" != 1 ] && [ "${1:-}" != recover-exit ]; then
  [ "$OPERA_ENABLED" = 1 ] && [ "$OPERA_SCOPE" = geo ] || exit 0
  geo_only=1
fi
MANAGED=false
if fsr_usque_managed; then MANAGED=true; fi

umask 077
IFACE="$USQUE_IFACE"
FAIL_FILE="$FSR_RUN/usque-fails"
OPEN="$FSR_RUN/usque-failopen"
OPERA_FAIL_FILE="$FSR_RUN/opera-fails"
OPERA_OPEN="$FSR_RUN/opera-failopen"
NOW="$(date +%s)" || exit 1
CHANNEL="$(fsr_route_iface)"
if [ "$MANAGED" = false ] && [ "$OPERA_AUTO_FALLBACK" != 1 ] &&
   [ "$OPERA_ENABLED" = 0 ] && [ ! -f "$OPEN" ] && [ "$CHANNEL" != opera0 ]; then exit 0; fi

opera_ready() {
  "$SCRIPT_DIR/opera-proxy.sh" status | jq -e '.tun_up==true and .running==true' >/dev/null 2>&1
}

# Preserve a manually selected tunnel across WARP restarts and recovery.
MANUAL=0
if { [ "$CHANNEL" = opera0 ] || [ "$OPERA_ENABLED" = 1 ]; } && [ ! -f "$FSR_RUN/opera-auto" ]; then
  if opera_ready; then
    MANUAL=1
  elif [ "$geo_only" = 0 ] && [ "$OPERA_ENABLED" = 1 ]; then
    if "$SCRIPT_DIR/opera-proxy.sh" apply && opera_ready; then MANUAL=1
    else fsr_log "watchdog: manual Opera tunnel unavailable"; fi
  fi
  if [ "$MANAGED" = false ] && [ "$OPERA_AUTO_FALLBACK" != 1 ] && [ "$OPERA_ENABLED" != 1 ] && [ ! -f "$OPEN" ]; then exit 0; fi
fi

# Keep healthy rules intact between probes. A new address, a late endpoint
# selection or changed DNS answers on an adopted link also need reconciliation.
manual_current() (
  . "$SCRIPT_DIR/opera-routes.sh"
  src="$(fsr_opera_warp_src)" || exit 1
  if [ "$OPERA_VIA_WARP" = 1 ]; then
    fsr_opera_service_ready "$src" || exit 1
  else
    [ ! -e "$FSR_RUN/opera-warp.applied" ] || exit 1
  fi
  if [ "$OPERA_SCOPE" = geo ]; then
    fsr_opera_split && fsr_route_active "$IFACE" || exit 1
  else
    fsr_route_active opera0 || exit 1
  fi
  previous="$(fsr_geo_live)" || exit 1
  expected="$(fsr_geo_domains)" || exit 1
  map="$FSR_RUN/geo-resolved"
  if [ -z "$expected" ]; then
    [ -z "$previous" ] && [ ! -e "$map" ]
    exit $?
  fi
  [ -f "$map" ] && [ ! -L "$map" ] && read -r stamp dns < "$map" || exit 1
  case "$stamp" in ''|*[!0-9]*) exit 1 ;; esac
  live="$(printf '%s\n' "$previous" | sort)"
  if [ "$NOW" -lt "$stamp" ] || [ $((NOW-stamp)) -ge "$FSR_GEO_TTL" ] ||
     [ "$dns" != "${EXTERNAL_DNS_IP:-127.0.0.1}" ] ||
     [ "$live" != "$(printf '%s\n' "$expected" | sort)" ]; then
    old="$(fsr_geo_addresses)" || exit 1
    fsr_geo_refresh && [ "$old" = "$(fsr_geo_addresses)" ] || exit 1
    # A missing DNS answer is retried on the next tick. Leave working WARP
    # and Opera rules intact unless an address or a live rule has changed.
    [ "$live" = "$(awk 'NR>1 && NF==2 {print $1}' "$map" | sort -u)" ] || exit 1
  fi
)

if [ "$geo_only" = 1 ]; then
  # No probes, start/stop, transport changes or fail-open transitions here.
  [ "$MANUAL" = 1 ] && [ ! -f "$OPEN" ] && [ ! -f "$FSR_RUN/arm.state" ] &&
    fsr_warp_link_up "$IFACE" || exit 0
  manual_current || "$SCRIPT_DIR/routes-sync.sh" up opera0
  exit $?
fi

check_ok() {
  fsr_warp_link_up "$IFACE" || return 1
  if [ "$MANAGED" = true ]; then fsr_warp_running true || return 1; fi
  # Verify the actual egress through this interface, even in Fail-Open.
  _trace="$(fsr_warp_trace "$IFACE")" || _trace=""
  if [ -n "$_trace" ]; then
    printf '%s\n' "$_trace" | tr -d '\r' | grep -Eq '^warp=(on|plus)$' || return 1
    fsr_cache_warp_trace "$IFACE" "$_trace" || return 1
    return 0
  fi
  # A blocked trace server need not imply a dead tunnel.
  code="$(curl -q --noproxy '*' --interface "$IFACE" -s -o /dev/null -w '%{http_code}' \
    --proto '=https' -m 4 https://www.youtube.com/generate_204 2>/dev/null)" || return 1
  [ "$code" = 204 ]
}

probe_again() {
  last="$(cat "$FSR_RUN/usque-probe-time" 2>/dev/null || echo 0)"
  case "$last" in ''|*[!0-9]*) last=0 ;; esac
  if [ "$last" -gt 0 ] && [ "$NOW" -ge "$last" ] && [ $((NOW - last)) -lt 900 ]; then return 0; fi
  # Failed and empty probes consume the cooldown too.
  fsr_warp_state usque-probe-time "$NOW" || return 1
  . "$SCRIPT_DIR/warp-probe.sh"
  result="$(mktemp "$FSR_RUN/auto-probe.XXXXXX")" || return 1
  if fsr_probe_run > "$result" && fsr_probe_pick "$result"; then
    rm -f "$result"
    fsr_warp_state usque-candidate "$PICK_IP $PICK_PORT $PICK_MODE" || return 1
    next="$PICK_MODE"
    fsr_log "watchdog: trying $next $PICK_IP:$PICK_PORT"
  else
    rm -f "$result"
    fsr_log "watchdog: no reachable WARP candidate"
  fi
}

EXIT_POLICY=0
if [ "$MANAGED" = true ] && [ "$USQUE_TRANSPORT" != awg ] && [ "$WARP_EXIT_MODE" != auto ]; then
  . "$SCRIPT_DIR/warp-country.sh"
  EXIT_POLICY=1
  if last="$(fsr_exit_failure)"; then
    # Do not interfere with the live apply/rollback transaction.
    [ ! -f "$FSR_RUN/arm.state" ] || exit 0
    if [ "$WARP_EXIT_FALLBACK" = opera ] && [ "$OPERA_AUTO_FALLBACK" = 1 ] &&
       [ "$CHANNEL" = opera0 ] && opera_ready && fsr_route_active opera0; then exit 0; fi
    if [ "${1:-}" = recover-exit ] || ! fsr_warp_running true; then
      fsr_exit_recover "$last" && exit 0
    fi
  fi
fi
[ "${1:-}" != recover-exit ] || exit 0

if check_ok; then
  opera_stalled=0
  if [ "$MANUAL" = 1 ]; then
    if fsr_opera_egress_ok; then
      rm -f "$OPERA_FAIL_FILE"
      if [ -f "$OPERA_OPEN" ]; then
        rm -f "$OPERA_OPEN" || exit 1
        fsr_log "watchdog: opera0 recovered, restoring routes"
        "$SCRIPT_DIR/routes-sync.sh" up opera0 || fsr_log "watchdog: manual Opera recovery failed"
      elif [ -f "$OPEN" ] || ! manual_current; then
        if ! FSR_WARP_RECOVER=1 "$SCRIPT_DIR/routes-sync.sh" up opera0; then
          "$SCRIPT_DIR/routes-sync.sh" up opera0 || fsr_log "watchdog: manual Opera recovery failed"
          exit 1
        fi
      fi
    else
      ofails=0
      if [ -f "$OPERA_FAIL_FILE" ]; then read -r ofails _oprev < "$OPERA_FAIL_FILE" || ofails=0; fi
      case "$ofails" in ''|*[!0-9]*) ofails=0 ;; esac
      if [ "$ofails" -gt 10000 ]; then ofails=4; fi
      ofails=$((ofails + 1))
      fsr_warp_state opera-fails "$ofails $NOW" || exit 1
      if [ "$ofails" -ge 2 ] && [ ! -e "$FSR_RUN/arm.state" ]; then
        opera_stalled=1
        if [ ! -f "$OPERA_OPEN" ]; then
          fsr_warp_state opera-failopen "$NOW" || exit 1
          fsr_log "watchdog: opera0 stalled — Fail-Open (falling back to $IFACE/WAN)"
        fi
        "$SCRIPT_DIR/routes-sync.sh" up "$IFACE" >/dev/null 2>&1 || true
        if [ "$ofails" -ge 4 ] && [ $((ofails % 2)) = 0 ]; then
          "$SCRIPT_DIR/opera-proxy.sh" apply >/dev/null 2>&1 || true
          if opera_ready && fsr_opera_egress_ok; then
            rm -f "$OPERA_OPEN" "$OPERA_FAIL_FILE"
            opera_stalled=0
            fsr_log "watchdog: opera0 restarted and recovered"
            "$SCRIPT_DIR/routes-sync.sh" up opera0 || fsr_log "watchdog: manual Opera recovery failed"
          fi
        fi
      fi
    fi
  fi
  if [ -f "$OPEN" ]; then
    # Keep the marker (and the fallback proxy) until routes really work.
    if [ "$MANUAL" = 0 ] || [ "$opera_stalled" = 1 ]; then
      if ! FSR_WARP_RECOVER=1 "$SCRIPT_DIR/routes-sync.sh" up "$IFACE" >/dev/null 2>&1; then
        if [ "$opera_stalled" = 0 ] && opera_ready; then "$SCRIPT_DIR/routes-sync.sh" up opera0 || fsr_log "watchdog: route recovery failed"; fi
        exit 1
      fi
    fi
    rm -f "$OPEN" || exit 1
    fsr_log "watchdog: WARP recovered, selected $(fsr_route_iface)"
  fi
  rm -f "$FAIL_FILE"
  if [ -f "$FSR_RUN/opera-auto" ]; then "$SCRIPT_DIR/opera-proxy.sh" recover || exit 1; fi
  exit 0
fi

fails=0
if [ -f "$FAIL_FILE" ]; then read -r fails _previous < "$FAIL_FILE" || fails=0; fi
case "$fails" in ''|*[!0-9]*) fails=0 ;; esac
if [ "$fails" -gt 10000 ]; then fails=4; fi
fails=$((fails + 1))
fsr_warp_state usque-fails "$fails $NOW" || exit 1
[ "$fails" -ge 2 ] || exit 0
if [ "$EXIT_POLICY" = 1 ] && [ ! -e "$FSR_RUN/warp-exit-failed" ] &&
   [ ! -e "$FSR_RUN/arm.state" ]; then
  fsr_exit_recover disconnected && exit 0
fi
if [ ! -f "$OPEN" ]; then
  fsr_warp_state usque-failopen "$NOW" || exit 1
  fsr_log "watchdog: $IFACE Fail-Open"
fi
if [ "$MANUAL" = 1 ]; then
  # The operator owns this selection. Keep both processes but remove the
  # failed service path and route all groups through the direct Opera TUN.
  if [ "$CHANNEL" != opera0 ] || [ -e "$FSR_RUN/opera-warp.applied" ] || ! fsr_route_active opera0; then
    "$SCRIPT_DIR/routes-sync.sh" up opera0 || exit 1
  fi
else
  # Remove the failing WARP path first. Subsequent failures must not tear
  # down an already working fallback or re-add every rule on each tick.
  "$SCRIPT_DIR/routes-sync.sh" down "$IFACE" >/dev/null 2>&1 || exit 1
  if [ "$OPERA_AUTO_FALLBACK" = 1 ] && [ "$OPERA_ENABLED" = 0 ] &&
     { [ "$EXIT_POLICY" = 0 ] || [ "$WARP_EXIT_FALLBACK" = opera ]; }; then
    if "$SCRIPT_DIR/opera-proxy.sh" fallback && opera_ready; then
      if ! fsr_route_active opera0; then
        "$SCRIPT_DIR/routes-sync.sh" up opera0 || fsr_log "watchdog: Opera routes unavailable"
      fi
    elif [ "$CHANNEL" = opera0 ]; then
      "$SCRIPT_DIR/routes-sync.sh" down opera0 || exit 1
    fi
  fi
fi
# No endpoint picks, profile writes or service commands in --adopt.
[ "$MANAGED" = true ] || exit 0
# Allow another complete check after each restart. Never override a pending edit.
[ $((fails % 2)) = 0 ] && [ ! -e "$FSR_RUN/arm.state" ] || exit 0
if [ "$USQUE_TRANSPORT" = awg ]; then
  # A fresh AWG launch selects its own endpoint. Do not rotate MASQUE
  # transport, SNI or country settings on a WireGuard failure.
  fsr_log "watchdog: reconnect $IFACE (awg)"
  fsr_restart_usque >/dev/null 2>&1
  exit $?
fi
fsr_warp_effective
next="$WARP_MODE"
if [ "$USQUE_TRANSPORT" = auto ]; then
  if [ "$next" = h2 ]; then next=h3; else next=h2; fi
fi
rm -f "$FSR_RUN/usque-candidate" || exit 1
# Rotate only the temporary name. Keep a working choice on recovery and
# probe with the same SNI that will be passed to the next managed launch.
if [ -z "$USQUE_SNI" ]; then
  fsr_warp_sni || exit 1
  rm -f "$FSR_RUN/warp-probe.json" || exit 1
  case "$WARP_SNI" in
    www.google.com) fsr_warp_state usque-sni ya.ru || exit 1 ;;
    ya.ru) rm -f "$FSR_RUN/usque-sni" || exit 1 ;;
    *) fsr_warp_state usque-sni www.google.com || exit 1 ;;
  esac
fi
if [ "$fails" -ge 4 ]; then probe_again || fsr_log "watchdog: endpoint probe failed"; fi
fsr_warp_state usque-mode "$next" || exit 1
fsr_log "watchdog: reconnect $IFACE ($next)"
fsr_restart_usque >/dev/null 2>&1 || exit 1
