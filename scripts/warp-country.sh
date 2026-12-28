#!/bin/sh
# Temporary WARP paths and the route hook for verified warp-cli sessions.

FSR_GATE_LIMIT=6

# The API is a bounded, unquoted VPN Gate CSV. Never interpolate host labels or
# country names from it. Rank a bounded set per ISO code, count every server.
fsr_gate_parse() {
  LC_ALL=C awk -F, -v now="$(date +%s)" -v limit="$FSR_GATE_LIMIT" '
    function ipv4(ip,oct,i) {
      if (split(ip,oct,".")!=4 || oct[1]==0 || oct[1]>=224) return 0
      for (i=1;i<=4;i++) if (oct[i]!~/^(0|[1-9][0-9]*)$/ || length(oct[i])>3 || oct[i]>255) return 0
      return 1
    }
    {sub(/\r$/, "")}
    NR==1 {if ($0=="*vpn_servers") start=1; next}
    NR==2 {
      if ($1=="#HostName" && $2=="IP" && $5=="Speed" && $7=="CountryShort" &&
          $8=="NumVpnSessions" && $15=="OpenVPN_ConfigData_Base64") header=1
      next
    }
    $0=="*" {done=1; next}
    $0=="" {next}
    done {bad=1; next}
    NF==15 && $7~/^[A-Z][A-Z]$/ && $5~/^[0-9]+$/ && length($5)<=15 &&
        $8~/^[0-9]+$/ && length($8)<=9 && ipv4($2) && $15~/^[a-zA-Z0-9+\/]+=?=?$/ &&
        length($15)>=4 && length($15)<=87000 && length($15)%4==0 {
      cc=$7; count[cc]++; total++
      for (k=1;k<=limit;k++) {
        if (!cfg[cc,k] || $5+0>speed[cc,k] || ($5+0==speed[cc,k] && $8+0<sessions[cc,k])) {
          for (j=limit;j>k;j--) {
            cfg[cc,j]=cfg[cc,j-1]; speed[cc,j]=speed[cc,j-1]; sessions[cc,j]=sessions[cc,j-1]
          }
          cfg[cc,k]="{\"ip\":\"" $2 "\",\"profile\":\"" $15 "\"}"
          speed[cc,k]=$5+0; sessions[cc,k]=$8+0
          break
        }
      }
    }
    END {
      if (!start || !header || !done || bad || !total) exit 1
      printf "{\"time\":%s,\"countries\":[",now
      for (cc in count) {
        printf "%s{\"cc\":\"%s\",\"count\":%d,\"servers\":[",sep,cc,count[cc]
        for (k=1;k<=limit && cfg[cc,k];k++) printf "%s%s",(k==1 ? "" : ","),cfg[cc,k]
        printf "]}"; sep=","
      }
      print "]}"
    }' "$1"
}

fsr_gate_refresh() (
  umask 077
  fsr_ensure_run_dir || exit 1
  cache="$FSR_RUN/vpngate-cache.json"
  [ ! -L "$cache" ] && [ ! -d "$cache" ] || exit 1
  work="$(mktemp -d "$FSR_RUN/gate.XXXXXX")" || exit 1
  trap 'rm -rf "$work"' 0
  trap 'exit 1' HUP INT TERM
  for path in warp direct; do
    set --
    if [ "$path" = warp ]; then
      fsr_warp_link_up "$USQUE_IFACE" || continue
      set -- --interface "$USQUE_IFACE"
    fi
    curl -q --noproxy '*' -fsS --proto '=https' --proto-redir '=https' --connect-timeout 8 -m 30 \
      --max-filesize 4194304 "$@" -o "$work/list" https://www.vpngate.net/api/iphone/ 2>/dev/null &&
      [ "$(wc -c < "$work/list")" -le 4194304 ] &&
      fsr_gate_parse "$work/list" > "$work/cache" &&
      chmod 600 "$work/cache" && mv -f "$work/cache" "$cache" && exit 0
  done
  exit 1
)

fsr_gate_cached() {
  [ -s "$FSR_RUN/vpngate-cache.json" ] && [ -f "$FSR_RUN/vpngate-cache.json" ] &&
    [ ! -L "$FSR_RUN/vpngate-cache.json" ]
}

fsr_gate_countries() {
  fsr_gate_cached || { echo '{"time":0,"countries":[]}'; return; }
  jq -ce '{time, countries:([.countries[] | {cc,count}] | sort_by(.cc))}' "$FSR_RUN/vpngate-cache.json" 2>/dev/null
}

# Warm a cold RAM cache before forking on Keenetic. The PID file will only
# describe the final client. Cache refresh in the panel runs under its lock.
fsr_exit_prepare_boot() {
  FSR_GATE_READY=0
  [ "$USQUE_TRANSPORT" != awg ] || return 0
  [ "$WARP_EXIT_MODE" = vpngate ] && [ ! -e "$FSR_RUN/warp-exit-failed" ] &&
    fsr_warp_cli_installed || return 0
  if ! fsr_gate_cached && ! fsr_gate_refresh; then
    fsr_warp_state warp-exit-failed catalog_unavailable
  elif fsr_gate_files "$FSR_RUN"; then
    FSR_GATE_READY=1
  else
    fsr_warp_state warp-exit-failed no_servers
  fi
}

fsr_gate_clear() {
  _n=0
  while [ "$_n" -lt "$FSR_GATE_LIMIT" ]; do
    rm -f "$1/warp-gate-$_n.ovpn" || return 1
    _n=$((_n+1))
  done
}

fsr_gate_files() (
  umask 077
  case "$WARP_EXIT_COUNTRY" in [A-Z][A-Z]) ;; *) exit 1 ;; esac
  fsr_gate_cached && fsr_gate_clear "$1" || exit 1
  n=0
  while [ "$n" -lt "$FSR_GATE_LIMIT" ]; do
    dest="$1/warp-gate-$n.ovpn"
    tmp="$(mktemp "$1/.ovpn.XXXXXX")" || exit 1
    if jq -er --arg cc "$WARP_EXIT_COUNTRY" --argjson n "$n" '
      .countries[] | select(.cc==$cc) | .servers[$n] | select(type=="object") |
      "# FSR-VPNGate " + .ip + "\n" + (.profile|@base64d)' "$FSR_RUN/vpngate-cache.json" > "$tmp" 2>/dev/null; then
      chmod 600 "$tmp" && mv -f "$tmp" "$dest" || { rm -f "$tmp"; exit 1; }
    else
      rm -f "$tmp" || exit 1
    fi
    n=$((n+1))
  done
)

fsr_exit_reason() {
  case "$1" in
    missing_cli|missing_donor|catalog_unavailable|no_servers|donor_failed|migration_failed|country_mismatch|\
    connection_failed|timeout|trace_failed|tun_failed|peer_mismatch|disconnected|fallback_failed) printf '%s\n' "$1" ;;
    *) return 1 ;;
  esac
}

fsr_exit_failure() (
  [ -f "$FSR_RUN/warp-exit-failed" ] && [ ! -L "$FSR_RUN/warp-exit-failed" ] || exit 1
  IFS= read -r _reason < "$FSR_RUN/warp-exit-failed" && fsr_exit_reason "$_reason"
)

fsr_exit_saved() { [ -s "$1" ] && [ -f "$1" ] && [ ! -L "$1" ]; }

# The same resolver and argument builder serves both the preview and daemon.
# The caller execs once, even when the CLI tries several catalogue entries.
fsr_exit_launch() {
  _kind="$1"; _work="$2"; _etc="$3"
  EXIT_REASON=missing_cli
  fsr_warp_cli_installed || return 1
  unset WARP_DONOR_ENV_FILE WARP_DONOR_ADDR WARP_DONOR_USER WARP_DONOR_PASS
  export GOMEMLIMIT="${GOMEMLIMIT_MB}MiB"
  if [ "$WARP_EXIT_MODE" = auto ]; then
    _transport="$USQUE_TRANSPORT"
    _attempt=7s
  else
    _transport=h3
    # The donor gets up to 15 seconds. Leave time for the direct HTTPS trace.
    _attempt=20s
  fi
  USQUE_TRANSPORT="$_transport" fsr_warp_effective
  fsr_warp_sni || return 1
  set -- "$FSR_SBIN/warp-cli" -config "$FSR_USQUE_DIR/config.json" -timeout "$_attempt" -transport "$_transport"
  [ -z "$WARP_IP" ] || set -- "$@" -endpoint "$WARP_IP"
  [ -z "$WARP_PORT" ] || set -- "$@" -port "$WARP_PORT"
  [ -z "$WARP_SNI" ] || set -- "$@" -sni "$WARP_SNI"
  EXIT_REASON=missing_donor
  case "$WARP_EXIT_MODE" in
    auto) [ "$_kind" = test ] || return 1 ;;
    vpngate)
      EXIT_REASON=no_servers
      if [ "$_kind" != live ] || [ "${FSR_GATE_READY:-0}" != 1 ]; then
        fsr_gate_files "$_work" || return 1
      fi
      set -- "$@" -expect "$WARP_EXIT_COUNTRY" -ovpn-route auto
      _count=0
      _n=0
      while [ "$_n" -lt "$FSR_GATE_LIMIT" ]; do
        _profile="$_work/warp-gate-$_n.ovpn"
        _n=$((_n+1))
        fsr_exit_saved "$_profile" || continue
        set -- "$@" -ovpn "$_profile"
        _count=$((_count+1))
      done
      [ "$_count" -gt 0 ] || return 1 ;;
    wg)
      fsr_exit_saved "$_etc/warp-donor.wg" || return 1
      set -- "$@" -wg "$_etc/warp-donor.wg" ;;
    socks5)
      fsr_exit_saved "$_etc/warp-donor.env" || return 1
      WARP_DONOR_ENV_FILE="$_etc/warp-donor.env"
      export WARP_DONOR_ENV_FILE
      set -- "$@" -donor env ;;
    *) return 1 ;;
  esac
  if [ "$_kind" = check ]; then
    exec "$@" -check-donor </dev/null >/dev/null 2>&1
  fi
  if [ "$_kind" = live ]; then
    set -- "$@" -tun "$USQUE_IFACE" -status-file "$FSR_RUN/usque-loc" -route-hook "$FSR_SCRIPTS/warp-country.sh"
    exec "$@" </dev/null >/dev/null 2>&1
  fi
  [ "$_kind" = test ] || return 1
  # Only preview can use the full per-profile budget plus cleanup time.
  _limit=32
  if [ "$WARP_EXIT_MODE" = vpngate ]; then _limit=$((FSR_GATE_LIMIT*20+4)); fi
  if command -v timeout >/dev/null 2>&1; then set -- timeout "$_limit" "$@"; fi
  exec "$@" </dev/null
}

# Validate JSON before extracting any field into the shell. Secret material
# travels from stdin to private files only, never through jq --arg or eval.
fsr_exit_input() {
  jq -se '
    def opaque: type=="string" and utf8bytelength<=255 and (explode|all(.>=32 and .!=127));
    select(length==1) | .[0] | select(type=="object" and
      (keys-["mode","country","fallback","wg","socks"]|length)==0 and
      (.mode=="auto" or .mode=="vpngate" or .mode=="wg" or .mode=="socks5") and
      (.fallback=="usque" or .fallback=="opera") and
      (if .mode=="vpngate" then (.country|type=="string" and length==2 and (explode|all(.>=65 and .<=90)))
       else (.country==null or .country=="") end)) |
      select(if has("wg") then .mode=="wg" and
        (.wg|type=="string" and length>0 and (explode|all(.==9 or .==10 or .==13 or .>=32)))
        else true end) |
      select(if has("socks") then .mode=="socks5" and
        (.socks|type=="object" and (keys-["address","user","password"]|length)==0 and
         (.address|opaque and length>0 and length<=21) and
         (if has("user") then (.user|opaque) else true end) and
         (if has("password") then (.password|opaque) else true end) and
         (((.user//"")=="")==((.password//"")=="")))
        else true end) | true' "$1/body" >/dev/null 2>&1 || return 1
  EXIT_MODE="$(jq -r .mode "$1/body")" &&
    EXIT_COUNTRY="$(jq -r '.country // ""' "$1/body")" &&
    EXIT_FALLBACK="$(jq -r .fallback "$1/body")" || return 1
  EXIT_ETC="$FSR_ETC"
  EXIT_FILE=""
  case "$EXIT_MODE" in
    wg)
      EXIT_FILE=warp-donor.wg
      if jq -e 'has("wg")' "$1/body" >/dev/null; then
        jq -r '.wg' "$1/body" | tr -d '\r' > "$1/$EXIT_FILE" || return 1
        awk '
          /^[[:space:]]*\[Interface\][[:space:]]*$/ {i++}
          /^[[:space:]]*\[Peer\][[:space:]]*$/ {p++}
          /^[[:space:]]*PrivateKey[[:space:]]*=/ {key++}
          END {if(i!=1 || p!=1 || key!=1) exit 1}' "$1/$EXIT_FILE" || return 1
        EXIT_ETC="$1"
      fi ;;
    socks5)
      EXIT_FILE=warp-donor.env
      if jq -e 'has("socks")' "$1/body" >/dev/null; then
        _addr="$(jq -er .socks.address "$1/body")" && fsr_valid_donor "$_addr" || return 1
        jq -r '.socks | ("WARP_DONOR_ADDR="+.address), ("WARP_DONOR_USER="+(.user//"")),
          ("WARP_DONOR_PASS="+(.password//""))' "$1/body" > "$1/$EXIT_FILE" || return 1
        EXIT_ETC="$1"
      fi ;;
  esac
  [ -z "$EXIT_FILE" ] || fsr_exit_saved "$EXIT_ETC/$EXIT_FILE"
}

fsr_exit_save() (
  fsr_in_operation && [ -s "$FSR_RUN/arm.state" ] && [ ! -L "$FSR_CONF" ] || exit 1
  if [ -n "$EXIT_FILE" ] && [ "$EXIT_ETC" = "$1" ]; then
    [ ! -L "$FSR_ETC/$EXIT_FILE" ] &&
      fsr_restore_file "$1/$EXIT_FILE" "$FSR_ETC/$EXIT_FILE" 600 || exit 1
  fi
  _live="$FSR_CONF"
  FSR_CONF="$1/fsr.conf"
  cp "$_live" "$FSR_CONF" &&
    fsr_set_conf WARP_EXIT_MODE "$EXIT_MODE" &&
    fsr_set_conf WARP_EXIT_COUNTRY "$EXIT_COUNTRY" &&
    fsr_set_conf WARP_EXIT_FALLBACK "$EXIT_FALLBACK" &&
    fsr_restore_file "$FSR_CONF" "$_live" 600
)

# A procd restart is asynchronous. Wait for a new owned PID and the trace of
# its new ifindex, not simply the successful delivery of SIGTERM to the old PID.
fsr_exit_wait() {
  _tries=0
  # Keep room inside the 60-second rollback window for routes and confirmation.
  # Include the service restart and polling overhead, even on a slow router.
  while [ "$_tries" -lt 48 ]; do
    _now="$(awk '{print int($1)}' /proc/uptime 2>/dev/null)" || return 1
    [ "$((_now-$2))" -lt 48 ] || return 1
    if [ "$USQUE_TRANSPORT" = awg ]; then
      [ ! -e "$FSR_RUN/awg-failed" ] || return 1
    else
      [ ! -e "$FSR_RUN/warp-exit-failed" ] || return 1
    fi
    _new="$(fsr_warp_process_pid)" || _new=""
    if [ -n "$_new" ] && [ "$_new" != "$1" ] && fsr_warp_link_up "$USQUE_IFACE"; then
      USQUE_LOC=""; USQUE_COLO=""
      if [ "$USQUE_TRANSPORT" = awg ]; then
        if fsr_awg_ready; then return 0; fi
      elif [ "$WARP_EXIT_MODE" = auto ]; then
        if ! fsr_warp_cli_running && ! fsr_awg_running; then return 0; fi
      elif fsr_warp_cli_running && fsr_read_warp_trace "$USQUE_IFACE" &&
           [ -n "$_warp" ] && [ -n "$USQUE_LOC" ] && [ -n "$USQUE_COLO" ] &&
           { [ "$WARP_EXIT_MODE" != vpngate ] || [ "$USQUE_LOC" = "$WARP_EXIT_COUNTRY" ]; }; then
        return 0
      fi
    fi
    _tries=$((_tries+1))
    sleep 1
  done
  return 1
}

fsr_exit_routes() {
  if [ -f "$FSR_RUN/usque-failopen" ] && [ "$WARP_EXIT_MODE" = auto ]; then
    fsr_warp_trace "$USQUE_IFACE" | tr -d '\r' | grep -Eq '^warp=(on|plus)$' || return 1
  fi
  _exit_iface="$USQUE_IFACE"
  if [ "$OPERA_ENABLED" = 1 ] &&
     "$FSR_SCRIPTS/opera-proxy.sh" status | jq -e '.tun_up and .running' >/dev/null 2>&1; then
    _exit_iface=opera0
  fi
  FSR_WARP_RECOVER=1 "$FSR_SCRIPTS/routes-sync.sh" up "$_exit_iface" >/dev/null 2>&1 &&
    fsr_route_active "$(fsr_route_iface)" && rm -f "$FSR_RUN/usque-failopen" || return 1
  [ ! -f "$FSR_RUN/opera-auto" ] || "$FSR_SCRIPTS/opera-proxy.sh" recover >/dev/null 2>&1
}

# This helper runs with the operation lock held by the caller. From now on
# both init systems select stock usque until a deliberate retry or rollback.
fsr_exit_recover() {
  fsr_usque_managed && fsr_in_operation && [ "$WARP_EXIT_MODE" != auto ] || return 1
  _why="$(fsr_exit_reason "$1")" || return 1
  fsr_warp_state warp-exit-failed "$_why" || return 1
  fsr_log "WARP exit: $_why"
  _recovered=0
  if [ "$WARP_EXIT_FALLBACK" = opera ] && [ "$OPERA_AUTO_FALLBACK" = 1 ] && [ "$OPERA_ENABLED" = 0 ]; then
    _had_open=0
    if [ -f "$FSR_RUN/usque-failopen" ]; then _had_open=1; fi
    if fsr_warp_state usque-failopen "$(date +%s)" &&
       "$FSR_SCRIPTS/opera-proxy.sh" fallback >/dev/null 2>&1 &&
       "$FSR_SCRIPTS/opera-proxy.sh" status | jq -e '.tun_up and .running' >/dev/null 2>&1 &&
       "$FSR_SCRIPTS/routes-sync.sh" up opera0 >/dev/null 2>&1 && fsr_route_active opera0; then
      _recovered=1
    elif [ "$_had_open" = 0 ]; then
      rm -f "$FSR_RUN/usque-failopen" || return 1
    fi
  fi
  # An already respawned ordinary tunnel (procd) must not be restarted again.
  if ! fsr_warp_cli_running && fsr_warp_running true; then return 0; fi
  fsr_restart_usque >/dev/null 2>&1 && return 0
  [ "$_recovered" = 1 ] && return 0
  fsr_log "WARP exit: fallback_failed"
  return 1
}

# Ignore manual invocations and delayed callbacks from a previous instance.
fsr_exit_owner() {
  fsr_warp_pidfile
  { fsr_pid_running "$_pidfile" warp-cli || fsr_pid_running "$_pidfile" awg; } &&
    [ "$_fsr_pid" = "$1" ]
}

# Set the failure marker before procd can respawn the process. On Keenetic a
# short, detached watchdog pass also covers failures between regular checks.
if [ "${0##*/}" = warp-country.sh ]; then
  PATH=/opt/sbin:/opt/bin:/usr/sbin:/usr/bin:/sbin:/bin
  export PATH
  SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)" || exit 1
  . "${FSR_LIB:-$SCRIPT_DIR/lib.sh}" || exit 1
  fsr_load_conf
  fsr_usque_managed && fsr_exit_owner "${PPID:-}" && fsr_ensure_run_dir || exit 1
  if fsr_awg_running; then
    case "${1:-}" in
      connected) [ "$USQUE_TRANSPORT" = awg ] || exit 1
        exec "$SCRIPT_DIR/routes-sync.sh" connect ;;
      disconnected) exec "$SCRIPT_DIR/routes-sync.sh" disconnect ;;
      failed)
        fsr_warp_state awg-failed failed || exit 1
        exec "$SCRIPT_DIR/routes-sync.sh" disconnect ;;
      *) exit 2 ;;
    esac
  fi
  fsr_gate_clear "$FSR_RUN" || exit 1
  case "${1:-}" in
    connected) exec "$SCRIPT_DIR/routes-sync.sh" connect ;;
    disconnected) exec "$SCRIPT_DIR/routes-sync.sh" disconnect ;;
    failed)
      reason="$(fsr_exit_reason "${2:-}")" || exit 1
      [ "$WARP_EXIT_MODE" != auto ] || exit 0
      fsr_warp_state warp-exit-failed "$reason" || exit 1
      (
        trap '' HUP
        sleep 2
        "$SCRIPT_DIR/usque-watchdog.sh" recover-exit
      ) </dev/null >/dev/null 2>&1 &
      exec "$SCRIPT_DIR/routes-sync.sh" disconnect ;;
    *) exit 2 ;;
  esac
fi
