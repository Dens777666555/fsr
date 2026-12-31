#!/bin/sh
# The CGI sources these functions for a cheap read-only status on each poll.
# Only the command entry point below can change process or configuration state.

# Prefer the platform install path. Continue to support existing manual
# Entware installations, including their exact original PID arguments.
fsr_opera_binary() {
  _op_bin="$FSR_SBIN/opera-proxy"
  if [ "$FSR_PLATFORM" = keenetic_entware ] && [ ! -e "$_op_bin" ] && [ ! -L "$_op_bin" ]; then
    _op_bin="$FSR_BIN/opera-proxy"
  fi
  [ -f "$_op_bin" ] && [ -x "$_op_bin" ]
}

fsr_opera_stamp() {
  # /proc/PID/stat field 22 is the start time. Ignore spaces in the comm field.
  awk '{sub(/^.*\) /, ""); if ($1 != "Z") print $20}' "/proc/$1/stat" 2>/dev/null
}

fsr_opera_owned() {
  case "${1:-18080}" in 18080|18081) ;; *) return 1 ;; esac
  [ -f "$FSR_RUN/opera-proxy.pid" ] && [ ! -L "$FSR_RUN/opera-proxy.pid" ] &&
    [ -f "$FSR_RUN/opera-proxy.owner" ] && [ ! -L "$FSR_RUN/opera-proxy.owner" ] || return 1
  IFS= read -r _op_pid < "$FSR_RUN/opera-proxy.pid" || return 1
  case "$_op_pid" in ''|0*|1|*[!0-9]*) return 1 ;; esac
  [ "${#_op_pid}" -le 7 ] || return 1
  IFS=' ' read -r _op_start _op_region _op_path < "$FSR_RUN/opera-proxy.owner" || return 1
  case "$_op_region" in EU|AM|AS) ;; *) return 1 ;; esac
  [ -n "$_op_start" ] && [ "$(fsr_opera_stamp "$_op_pid")" = "$_op_start" ] || return 1
  _op_exe="$(readlink "/proc/$_op_pid/exe" 2>/dev/null)" || return 1
  [ "$_op_exe" = "$_op_path" ] || [ "$_op_exe" = "$_op_path (deleted)" ] || return 1
  # Check our exact arguments as well as the executable and PID generation.
  _op_args="$(tr '\000' '\n' 2>/dev/null < "/proc/$_op_pid/cmdline")" || return 1
  # Only the complete optional suffix is allowed. Keep exact legacy argv.
  _op_first="$(printf '\n%s\n%s' -server-selection first)"
  _op_args="${_op_args%"$_op_first"}"
  for _op_exec in "$FSR_SBIN/opera-proxy" "$FSR_BIN/opera-proxy"; do
    if [ "$_op_args" = "$(printf '%s\n' "$_op_exec" -bind-address "127.0.0.1:${1:-18080}" -country "$_op_region")" ]; then
      _op_socks=0
      return 0
    elif [ "$_op_args" = "$(printf '%s\n' "$_op_exec" -socks-mode -bind-address "127.0.0.1:${1:-18080}" -country "$_op_region")" ]; then
      _op_socks=1
      return 0
    fi
  done
  return 1
}

fsr_opera_auto_owned() {
  [ -f "$FSR_RUN/opera-auto" ] && [ ! -L "$FSR_RUN/opera-auto" ] &&
    [ "$(cat "$FSR_RUN/opera-auto")" = "$_op_pid $_op_start" ]
}

fsr_opera_listening() (
  set +f
  # The second port is used only inside a private, temporary region probe.
  case "${2:-18080}" in 18080) hex=46A0 ;; 18081) hex=46A1 ;; *) exit 1 ;; esac
  _op_inode="$(awk -v p="$hex" '($2=="0100007F:" p || $2=="7F000001:" p) && $4=="0A" {print $10; exit}' /proc/net/tcp 2>/dev/null)"
  [ -n "$_op_inode" ] || return 1
  for _op_fd in "/proc/$1/fd/"*; do
    if [ "$(readlink "$_op_fd" 2>/dev/null)" = "socket:[$_op_inode]" ]; then return 0; fi
  done
  return 1
)

# The HEV service from opkg (if any) has a different config and is never
# stopped here. Match the process generation, executable and exact argv.
fsr_hev_owned() {
  [ -f "$FSR_RUN/opera-tun.pid" ] && [ ! -L "$FSR_RUN/opera-tun.pid" ] &&
    [ -f "$FSR_RUN/opera-tun.owner" ] && [ ! -L "$FSR_RUN/opera-tun.owner" ] &&
    read -r _hev_pid < "$FSR_RUN/opera-tun.pid" || return 1
  case "$_hev_pid" in ''|0*|1|*[!0-9]*) return 1 ;; esac
  [ "${#_hev_pid}" -le 7 ] &&
    read -r _hev_start _hev_path < "$FSR_RUN/opera-tun.owner" &&
    [ -n "$_hev_start" ] && [ "$(fsr_opera_stamp "$_hev_pid")" = "$_hev_start" ] || return 1
  _hev_exe="$(readlink "/proc/$_hev_pid/exe" 2>/dev/null)" || return 1
  [ "$_hev_exe" = "$_hev_path" ] || [ "$_hev_exe" = "$_hev_path (deleted)" ] || return 1
  _hev_args="$(tr '\000' '\n' 2>/dev/null < "/proc/$_hev_pid/cmdline")" || return 1
  for _hev_exec in "$FSR_BIN/hev-socks5-tunnel" "$FSR_SBIN/hev-socks5-tunnel"; do
    [ "$_hev_args" = "$(printf '%s\n' "$_hev_exec" "$FSR_RUN/opera-tun.yml")" ] && return 0
  done
  return 1
}

fsr_hev_ready() {
  fsr_hev_owned && fsr_warp_link_up opera0 &&
    ip -4 addr show dev opera0 2>/dev/null | awk '$1=="inet" && $2=="172.16.0.3/32" {ok=1} END{exit !ok}'
}

fsr_opera_tun_up() {
  fsr_opera_owned && [ "$_op_socks" = 1 ] && fsr_opera_listening "$_op_pid" && fsr_hev_ready
}

fsr_hev_stop() {
  if fsr_hev_owned; then
    kill -TERM "$_hev_pid" 2>/dev/null || { ! fsr_hev_owned || return 6; }
    _hev_wait=0
    while fsr_hev_owned; do
      [ "$_hev_wait" -lt $((5 * _op_hz)) ] || return 6
      fsr_opera_tick
      _hev_wait=$((_hev_wait + 1))
    done
  fi
  rm -f "$FSR_RUN/opera-tun.pid" "$FSR_RUN/opera-tun.owner" "$FSR_RUN/opera-tun.yml" || return 6
}

fsr_hev_start() {
  _hev_real="$(readlink -f "$_hev_bin")" || return 5
  _hev_cfg="$FSR_RUN/opera-tun.yml"
  # No misc.pid-file. HEV must stay in the foreground as our direct child.
  (set -C; cat > "$_hev_cfg" <<'YAML'
tunnel:
  name: opera0
  mtu: 1280
  ipv4: 172.16.0.3
socks5:
  address: 127.0.0.1
  port: 18080
YAML
  ) || return 5
  (
    trap '' HUP
    exec env -i PATH="$PATH" "$_hev_bin" "$_hev_cfg"
  ) </dev/null >&9 2>&1 9>&- &
  _hev_child=$!
  _hev_ticks="$(fsr_opera_stamp "$_hev_child")" || _hev_ticks=""
  if [ -z "$_hev_ticks" ] ||
     ! printf '%s %s\n' "$_hev_ticks" "$_hev_real" > "$FSR_RUN/opera-tun.owner" ||
     ! printf '%s\n' "$_hev_child" > "$FSR_RUN/opera-tun.pid"; then
    # Direct child, never a PID fetched from disk.
    kill -TERM "$_hev_child" 2>/dev/null || true
    return 5
  fi
  _hev_try=0
  while [ "$_hev_try" -lt $((5 * _op_hz)) ]; do
    fsr_opera_tick
    fsr_opera_tun_up && return 0
    fsr_hev_owned || break
    _hev_try=$((_hev_try+1))
  done
  return 5
}

fsr_opera_tun_free() (
  # Do not assign a duplicate router address or attach to an existing TUN.
  if ip link show opera0 >/dev/null 2>&1; then exit 1; fi
  addresses="$(ip -4 addr show 2>/dev/null)" || exit 1
  printf '%s\n' "$addresses" | awk '$1=="inet" && $2 ~ /^172\.16\.0\.3(\/|$)/ {busy=1} END{exit busy+0}'
)

# Alpine / Entware builds differ on fractional sleep. Keep the original
# wall-clock deadlines even when only whole seconds are available.
fsr_opera_tick() {
  if [ "$_op_hz" = 10 ]; then sleep 0.1; else sleep 1; fi
}

fsr_opera_capabilities() (
  cd "$FSR_RUN/opera" || exit 1
  # Some firmware provides the applet without a standalone timeout symlink.
  if command -v timeout >/dev/null 2>&1; then set -- timeout 3
  elif busybox timeout 1 true >/dev/null 2>&1; then set -- busybox timeout 3
  else set --; fi
  "$@" env -i PATH="$PATH" HOME="$FSR_RUN/opera" "$_op_bin" -h </dev/null 2>&1 |
    awk '$1=="-socks-mode" {socks=1}
         $1~/^-/ {selection=($1=="-server-selection")}
         selection && /(^|[^a-z])first([^a-z]|$)/ {fast=1}
         END {print socks+0, fast+0}'
)

# Only fixed diagnostics cross the pipe. A single upstream line may contain
# both a useful event and credentials, addresses or an entire API response.
# Reuse the same allowlist when reading the file back for the panel.
fsr_opera_event() {
  case "$1 " in
    *[Cc]ode[=:]'801'[!0-9]*|*'code":801'[!0-9]*|*'code: 801'[!0-9]*|*'API'*[!0-9.]801[!0-9]*)
      _event='Opera API 801' ;;
    *'address already in use'*) _event='18080: address already in use' ;;
    *'Starting server selection'*) _event='Starting server selection' ;;
    *'Selected endpoint'*) _event='Selected endpoint' ;;
    *'Discover for country'*|*'Discover endpoints'*) _event='Discover endpoints' ;;
    *'opera-proxy client version'*|*'Starting opera-proxy'*) _event='Starting opera-proxy' ;;
    *'Starting proxy server'*) _event='Starting proxy server' ;;
    *'Init complete'*) _event='Init complete' ;;
    *'Failed to start'*) _event='Failed to start' ;;
    *'Login refresh failed'*) _event='Login refresh failed' ;;
    *'i/o timeout'*|*'context deadline exceeded'*) _event='i/o timeout' ;;
    *'connection refused'*) _event='connection refused' ;;
    *'no such host'*) _event='no such host' ;;
    *'socks5 tunnel open'*) _event='hev-socks5-tunnel: socks5 tunnel open failed' ;;
    *'socks5 tunnel mtu'*|*'socks5 tunnel ipv4'*|*'socks5 tunnel state'*|*'socks5 tunnel netif'*)
      _event='hev-socks5-tunnel: tun failed' ;;
    *'socks5 tunnel offload'*) _event='hev-socks5-tunnel: socks5 tunnel offload' ;;
    *'Starting hev-socks5-tunnel'*) _event='Starting hev-socks5-tunnel' ;;
    *'tun'*'failed'*|*'Failed to open tun'*|*'Failed to create tun'*) _event='hev-socks5-tunnel: tun failed' ;;
    *'Trying local HTTP'*) _event='Trying local HTTP' ;;
    *) return 1 ;;
  esac
}

fsr_opera_log_tail() (
  _file="$FSR_RUN/opera-last.log"
  [ -f "$_file" ] && [ ! -L "$_file" ] || exit 0
  tail -n 8 "$_file" 2>/dev/null | while IFS= read -r _line; do
    fsr_opera_event "$_line" && [ "$_event" = "$_line" ] || continue
    printf '%s\n' "$_event"
  done
)

fsr_opera_capture() (
  umask 077
  _hint=start_failed
  # Preserve the failed attempt when the manager relaunches the old region.
  if [ "${1:-}" = restore ]; then
    set --
    while IFS= read -r _previous; do
      [ -z "$_previous" ] || set -- "$@" "$_previous"
    done <<EOF
$(fsr_opera_log_tail)
EOF
  else
    set --
  fi
  while IFS= read -r _line || [ -n "$_line" ]; do
    fsr_opera_event "$_line" || continue
    case "$_event" in
      'Selected endpoint')
        if _ip="$(fsr_opera_endpoint "$_line")"; then
          fsr_warp_state opera-endpoint "$_ip" || fsr_log "Opera: endpoint state unavailable"
        fi ;;
      'Opera API 801') _hint=region_unavailable ;;
      '18080: address already in use') _hint=port_busy ;;
      'Starting server selection') [ "$_hint" != start_failed ] || _hint=selection ;;
    esac
    # Keep the cause even when it scrolls out of the 30-line window.
    set -- "$@" "$_event"
    if [ "$#" -gt 30 ]; then shift; fi
    fsr_warp_state opera-last.log "$(printf '%s\n' "$@")" || continue
  done
  printf '%s\n' "$_hint"
)

fsr_opera_failure() {
  case "$1:$2" in
    port_busy:*|region_unavailable:*) printf '%s\n' "$1" ;;
    selection:1) echo endpoints_timeout ;;
    *) echo start_failed ;;
  esac
}

fsr_opera_diagnostics() (
  _reason="" _region=""
  _file="$FSR_RUN/opera-last-reason"
  if [ -f "$_file" ] && [ ! -L "$_file" ] && read -r _why _where < "$_file"; then
    case "$_why" in
      endpoints_timeout|region_unavailable|port_busy|tun_failed|start_failed)
        case "$_where" in EU|AM|AS) _reason="$_why"; _region="$_where" ;; esac ;;
    esac
  fi
  printf '"last_reason":"%s","last_region":"%s","log_tail":[' "$_reason" "$_region"
  if [ -f "$FSR_RUN/opera-last.log" ]; then
    fsr_opera_log_tail | awk '{ printf "%s\"%s\"", (NR>1?",":""), $0 }'
  fi
  printf ']'
)

fsr_opera_status() {
  _op_installed=false
  _op_running=false
  _op_active=""
  _op_auto=false
  _op_tun_installed=false
  _op_tun_up=false
  _op_mode=local_proxy
  if fsr_opera_binary; then _op_installed=true; fi
  if fsr_hev_binary; then _op_tun_installed=true; fi
  if fsr_opera_owned && fsr_opera_listening "$_op_pid"; then
    if [ "$_op_socks" = 0 ]; then
      _op_running=true
    elif fsr_hev_ready; then
      _op_running=true
      _op_tun_up=true
      _op_mode=transparent
    fi
    _op_active="$_op_region"
    if fsr_opera_auto_owned; then _op_auto=true; fi
  fi
  printf '{"installed":%s,"enabled":%s,"running":%s,"region":"%s","active_region":"%s","listen":"127.0.0.1:18080","auto_fallback":%s,"fallback_active":%s,' \
    "$_op_installed" "$OPERA_ENABLED" "$_op_running" "$OPERA_REGION" "$_op_active" "$OPERA_AUTO_FALLBACK" "$_op_auto"
  printf '"tun_installed":%s,"tun_up":%s,"tun_iface":"opera0","mode":"%s",' \
    "$_op_tun_installed" "$_op_tun_up" "$_op_mode"
  _op_scope="$OPERA_SCOPE" _op_via=false _op_ready=false _op_routed=0 _op_cached=""
  _op_hosts="$(fsr_geo_domains)" || _op_hosts=""
  _op_count="$(printf '%s\n' "$_op_hosts" | awk 'NF {n++} END {print n+0}')"
  if [ "$_op_running" = true ]; then
    if _op_src="$(fsr_opera_warp_src)" && fsr_opera_service_ready "$_op_src"; then _op_via=true; fi
    if [ "$_op_tun_up" = true ]; then
      if fsr_opera_split; then _op_scope=geo; else _op_scope=all; fi
      if _op_live="$(fsr_geo_live)"; then
        _op_ready=true
        if [ "$_op_scope" = geo ]; then _op_cached="$(fsr_geo_last_good "$_op_live")" || _op_cached=""; fi
        _op_routed="$(printf '%s\n' "$_op_live" | awk 'NF {n++} END {print n+0}')"
      fi
    fi
  fi
  printf '"scope":"%s","effective_scope":"%s","via_warp":%s,"routes_ready":%s,"geo_count":%s,"geo_routed":%s,' \
    "$OPERA_SCOPE" "$_op_scope" "$_op_via" "$_op_ready" "$_op_count" "$_op_routed"
  printf '"geo_dns_last_success":%s,' "${_op_cached:-null}"
  fsr_opera_diagnostics
  printf '}'
}

fsr_opera_listener_stop() {
  if fsr_opera_owned "$_op_port"; then
    kill -TERM "$_op_pid" 2>/dev/null || { ! fsr_opera_owned "$_op_port" || return 6; }
    _op_wait=0
    while fsr_opera_owned "$_op_port"; do
      [ "$_op_wait" -lt $((5 * _op_hz)) ] || return 6
      fsr_opera_tick
      _op_wait=$((_op_wait + 1))
    done
  fi
  # An old PID may now belong to an unrelated process. Never signal it.
  rm -f "$FSR_RUN/opera-proxy.pid" "$FSR_RUN/opera-proxy.owner" "$FSR_RUN/opera-auto" || return 6
}

fsr_opera_stop() {
  if [ "$(fsr_route_iface)" = opera0 ]; then
    "$FSR_SCRIPTS/routes-sync.sh" down opera0 || return 6
  elif fsr_opera_split; then
    if fsr_opera_warp_src >/dev/null; then
      "$FSR_SCRIPTS/routes-sync.sh" up "$USQUE_IFACE" || return 6
    else
      "$FSR_SCRIPTS/routes-sync.sh" down || return 6
    fi
  fi
  fsr_hev_stop || return 6
  fsr_opera_listener_stop || return 6
  fsr_opera_service_clear || return 6
  rm -f "$FSR_RUN/opera-endpoint" "$FSR_RUN/opera-failopen" "$FSR_RUN/opera-fails" || return 6
}

# Route only verified SOCKS + HEV pairs. A plain listener is never a route.
# The watchdog makes its own explicit selection for the fallback command.
fsr_opera_select() {
  if fsr_opera_tun_up; then
    _restore_warp=0
    if [ "$_was_iface" = "$USQUE_IFACE" ] && fsr_route_active "$USQUE_IFACE"; then _restore_warp=1; fi
    if ! FSR_OPERA_SCOPE="$_scope" FSR_OPERA_WARP="$OPERA_VIA_WARP" FSR_GEO_PENDING="$_pending" \
        "$FSR_SCRIPTS/routes-sync.sh" up opera0; then
      if [ "$_restore_warp" = 1 ] && [ ! -f "$FSR_RUN/usque-failopen" ]; then
        "$FSR_SCRIPTS/routes-sync.sh" up "$USQUE_IFACE" || fsr_log "Opera: could not restore WARP routes"
      fi
      return 6
    fi
  elif [ "$_was_iface" = opera0 ] && [ ! -f "$FSR_RUN/usque-failopen" ] && fsr_warp_link_up "$USQUE_IFACE"; then
    "$FSR_SCRIPTS/routes-sync.sh" up "$USQUE_IFACE" || return 6
  fi
}

# Validate discovery and SOCKS startup while the current listener, HEV,
# endpoint and routing ledgers are still live. No request can select this
# private port or publish probe state as a running instance.
fsr_opera_region_probe() (
  _live="$FSR_RUN"
  _op_port=18081
  if awk '$2 ~ /^(00000000|0100007F|7F000001):46A1$/ && $4=="0A" {busy=1} END {exit !busy}' /proc/net/tcp; then
    exit 13
  fi
  fsr_opera_binary || exit 3
  _op_real="$(readlink -f "$_op_bin")" || exit 3
  _trial_dir="$(mktemp -d "$_live/opera.lock/trial.XXXXXX")" || exit 8
  FSR_RUN="$_trial_dir"
  trap 'fsr_opera_listener_stop || exit 6; rm -rf "$_trial_dir"' 0
  trap 'exit 6' HUP INT TERM
  _start_reason=""
  _rc=0
  fsr_opera_session "$1" || _rc=$?
  [ "$_rc" != 0 ] || exit 0
  [ "$_rc" != 6 ] || exit 6
  _tail="$(fsr_opera_log_tail)"
  (FSR_RUN="$_live"; fsr_warp_state opera-last.log "$_tail") || exit 7
  (FSR_RUN="$_live"; fsr_warp_state opera-last-reason "${_start_reason:-start_failed} $1") || exit 7
  exit 12
)

fsr_opera_start() {
  fsr_opera_binary || return 3
  _op_real="$(readlink -f "$_op_bin")" || return 3
  if fsr_opera_owned && [ "$_op_region" = "$1" ] && fsr_opera_listening "$_op_pid"; then
    if { [ "$_op_socks" = 0 ] && [ "$_pending" = 0 ]; } || fsr_hev_ready; then
      fsr_opera_service_sync || return 6
      return 0
    fi
  fi
  if [ "$_keep_tun" = 1 ]; then
    fsr_hev_ready && fsr_opera_listener_stop || return 6
    rm -f "$FSR_RUN/opera-endpoint" || return 6
  else
    fsr_opera_stop || return 6
  fi
  _start_rc=0
  _start_reason=""
  if [ "${2:-}" != restore ]; then
    rm -f "$FSR_RUN/opera-last.log" "$FSR_RUN/opera-last-reason" || return 5
  fi
  if awk '$2 ~ /^(00000000|0100007F|7F000001):46A0$/ && $4=="0A" {found=1} END{exit !found}' /proc/net/tcp 2>/dev/null; then
    _start_rc=4
    _start_reason=port_busy
    fsr_warp_state opera-last.log '18080: address already in use' || true
  else
    fsr_opera_session "$@" || _start_rc=$?
  fi
  if [ "$_start_rc" = 5 ] && [ -z "$_start_reason" ]; then _start_reason=start_failed; fi
  if [ -n "$_start_reason" ] && [ "${2:-}" != restore ]; then
    fsr_warp_state opera-last-reason "$_start_reason $1" || fsr_log "Opera: cannot save startup diagnostics"
  fi
  return "$_start_rc"
}

fsr_opera_session() {
  [ ! -L "$FSR_RUN/opera" ] && mkdir -p "$FSR_RUN/opera" || return 5
  _pipe_dir="$(mktemp -d "$FSR_RUN/opera-log.XXXXXX")" || return 5
  _pipe="$_pipe_dir/events"
  if ! mkfifo "$_pipe" 2>/dev/null && ! busybox mkfifo "$_pipe" 2>/dev/null; then
    rmdir "$_pipe_dir"
    return 5
  fi
  # One reader for both streams. Keep the pipe off CGI descriptors and the
  # real children behind exec, so $! still identifies each owned executable.
  (
    trap '' HUP
    unset FSR_LOCK_RECEIPT
    fsr_opera_capture "${2:-}" < "$_pipe" > "$_pipe_dir/hint"
  ) </dev/null >/dev/null 2>&1 &
  _session_rc=0
  _timed_out=0
  fsr_opera_try "$1" 9>"$_pipe" || _session_rc=$?
  if [ "$_session_rc" = 5 ]; then
    # A stopped child closes the last writer. Bound the drain even if a
    # broken executable leaked a descriptor to another process.
    [ -s "$_pipe_dir/hint" ] || sleep 1
    _hint=""
    IFS= read -r _hint < "$_pipe_dir/hint" || true
    _start_reason="$(fsr_opera_failure "$_hint" "$_timed_out")"
  fi
  rm -f "$_pipe" "$_pipe_dir/hint"
  rmdir "$_pipe_dir"
  return "$_session_rc"
}

fsr_opera_try() {
  read -r _op_can_socks _op_can_first <<EOF
$(fsr_opera_capabilities)
EOF
  if [ "$_op_port" = 18081 ] || [ "$_keep_tun" = 1 ]; then
    # A plain HTTP fallback would leave the retained TUN without a SOCKS peer.
    [ "$_op_can_socks" = 1 ] || return 5
    fsr_opera_launch "$1" -socks-mode || return $?
    [ "$_op_port" = 18081 ] || fsr_opera_tun_up || return 6
    return 0
  fi
  if [ "$_op_can_socks" = 1 ] && fsr_hev_binary; then
    if ! fsr_opera_tun_free; then
      _start_reason=tun_failed
    elif fsr_opera_launch "$1" -socks-mode; then
      printf '%s\n' 'Starting hev-socks5-tunnel' >&9
      if fsr_opera_tun_free && fsr_hev_start; then return 0; fi
      _start_reason=tun_failed
    else
      _launch_rc=$?
      # A second, plain HTTP listener cannot satisfy a transparent geo request.
      if [ "$_pending" = 1 ] || [ "$_launch_rc" = 6 ]; then return "$_launch_rc"; fi
    fi
    if [ "$_start_reason" = tun_failed ]; then printf '%s\n' 'hev-socks5-tunnel: tun failed' >&9; fi
    fsr_opera_stop || return 6
    [ "$_pending" != 1 ] || return 11
    printf '%s\n' 'Trying local HTTP' >&9
    fsr_log "Opera: tunnel startup failed, falling back to local HTTP"
  fi
  [ "$_pending" != 1 ] || return 11
  fsr_opera_launch "$1"
}

fsr_opera_launch() {
  [ "$_op_port" = 18081 ] || fsr_opera_service_sync || return 6
  printf '%s\n' 'Starting opera-proxy' >&9
  # Keep any proxy working files private and outside the web root.
  (
    trap '' HUP
    cd "$FSR_RUN/opera" || exit 1
    _country="$1"; shift
    set -- "$@" -bind-address "127.0.0.1:$_op_port" -country "$_country"
    if [ "$_op_can_first" = 1 ]; then set -- "$@" -server-selection first; fi
    exec env -i PATH="$PATH" HOME="$FSR_RUN/opera" "$_op_bin" "$@"
  ) </dev/null >&9 2>&1 9>&- &
  _op_child=$!
  _op_ticks="$(fsr_opera_stamp "$_op_child")" || _op_ticks=""
  if [ -z "$_op_ticks" ] ||
     ! printf '%s %s %s\n' "$_op_ticks" "$1" "$_op_real" > "$FSR_RUN/opera-proxy.owner" ||
     ! printf '%s\n' "$_op_child" > "$FSR_RUN/opera-proxy.pid"; then
    # This is the child we just spawned, never a PID read from a file.
    kill -TERM "$_op_child" 2>/dev/null || true
    rm -f "$FSR_RUN/opera-proxy.pid" "$FSR_RUN/opera-proxy.owner"
    return 5
  fi
  _op_try=0
  _op_limit=$((12 * _op_hz))
  while [ "$_op_try" -lt "$_op_limit" ]; do
    fsr_opera_tick
    fsr_opera_owned "$_op_port" || break
    if fsr_opera_listening "$_op_pid" "$_op_port"; then
      [ "$_op_port" = 18081 ] || fsr_opera_service_sync || return 6
      return 0
    fi
    _op_try=$((_op_try + 1))
  done
  if [ "$_op_try" -eq "$_op_limit" ]; then _timed_out=1; fi
  if [ "$_op_port" = 18081 ] || [ "$_keep_tun" = 1 ]; then
    fsr_opera_listener_stop || return 6
  else
    fsr_opera_stop || return 6
  fi
  return 5
}

fsr_opera_save() {
  [ -f "$FSR_CONF" ] && [ ! -L "$FSR_CONF" ] || return 7
  _op_tmp="$(mktemp "$FSR_CONF.opera.XXXXXX")" || return 7
  awk -v enabled="$1" -v region="$2" -v auto="$3" -v scope="$4" -v via="$OPERA_VIA_WARP" '
    !/^[[:space:]]*(OPERA_ENABLED|OPERA_REGION|OPERA_AUTO_FALLBACK|OPERA_SCOPE|OPERA_VIA_WARP)[[:space:]]*=/ {print}
    END {
      print "OPERA_ENABLED=\"" enabled "\""; print "OPERA_REGION=\"" region "\""
      print "OPERA_AUTO_FALLBACK=\"" auto "\""
      print "OPERA_SCOPE=\"" scope "\""; print "OPERA_VIA_WARP=\"" via "\""
    }
  ' "$FSR_CONF" > "$_op_tmp" && chmod 600 "$_op_tmp" && mv -f "$_op_tmp" "$FSR_CONF" || {
    rm -f "$_op_tmp"
    return 7
  }
}

fsr_opera_main() {
  umask 077
  if [ "${1:-status}" = status ]; then
    fsr_load_conf
    fsr_opera_status
    printf '\n'
    return
  fi
  if [ "$1" = install ]; then
    exec sh "$FSR_SCRIPTS/updater.sh" opera
  fi
  fsr_ensure_run_dir || return 8
  mkdir "$FSR_RUN/opera.lock" 2>/dev/null || return 8
  trap 'rm -f "$FSR_RUN/opera.lock/geo_exit.list" "$FSR_RUN/opera.lock/previous"; rmdir "$FSR_RUN/opera.lock" 2>/dev/null || true' 0
  trap 'exit 1' HUP INT TERM
  fsr_load_conf
  _auto="$OPERA_AUTO_FALLBACK"
  _scope="$OPERA_SCOPE" _pending=0 _requested=""
  _op_hz=1 _op_port=18080 _keep_tun=0
  if sleep 0.01 2>/dev/null; then _op_hz=10; fi
  _old_via="$OPERA_VIA_WARP"
  _was_iface="$(fsr_route_iface)"
  case "$1" in
    start) rm -f "$FSR_RUN/opera-failopen" "$FSR_RUN/opera-fails"; _want=1; _region="${2:-$OPERA_REGION}" ;;
    stop) fsr_opera_stop && fsr_opera_select; return $? ;;
    recover)
      # Never stop a manual instance, even if a stale flag survived reboot.
      if [ "$OPERA_ENABLED" = 0 ] && [ -f "$FSR_RUN/opera-auto" ] &&
         { ! fsr_opera_owned || fsr_opera_auto_owned; }; then
        fsr_opera_stop || return 6
      fi
      rm -f "$FSR_RUN/opera-auto"
      return $? ;;
    fallback)
      [ "$_auto" = 1 ] && [ "$OPERA_ENABLED" = 0 ] && [ -f "$FSR_RUN/usque-failopen" ] || return 0
      fsr_opera_binary || return 0
      if fsr_opera_owned && ! fsr_opera_auto_owned; then return 0; fi
      _want=0; _region="$OPERA_REGION" ;;
    apply) _want="$OPERA_ENABLED"; _region="$OPERA_REGION" ;;
    configure) rm -f "$FSR_RUN/opera-failopen" "$FSR_RUN/opera-fails"; _want="${2:-}"; _region="${3:-}"; _auto="${4:-$_auto}"; _scope="${5-$_scope}" ;;
    geo-add)
      rm -f "$FSR_RUN/opera-failopen" "$FSR_RUN/opera-fails"
      [ -n "${2:-}" ] && [ "$#" = 2 ] || return 2
      fsr_opera_warp_src >/dev/null || return 10
      fsr_hev_binary || return 11
      _want=1; _region=EU; _scope=geo; OPERA_VIA_WARP=1
      _pending=1; _requested="$2"
      fsr_geo_stage "$_requested" || return $?
      ;;
    *) return 2 ;;
  esac
  case "$_scope" in geo|all) ;; *) return 2 ;; esac
  case "$_want:$_auto" in [01]:[01]) ;; *) return 2 ;; esac
  case "$_region" in EU|AM|AS) ;; *) return 2 ;; esac
  _was=""; _was_auto=0
  if fsr_opera_owned; then
    _was="$_op_region"
    if fsr_opera_auto_owned; then _was_auto=1; fi
  fi
  _rc=0
  if [ -n "$_was" ] && [ "$_region" != "$_was" ] &&
     { [ "$_want" = 1 ] || { [ "$_auto" = 1 ] && [ -f "$FSR_RUN/usque-failopen" ]; }; } &&
     fsr_opera_tun_up; then
    _keep_tun=1
    fsr_opera_region_probe "$_region" || _rc=$?
    fsr_opera_tun_up && [ "$_op_region" = "$_was" ] || return 6
    [ "$_rc" = 0 ] || return "$_rc"
  fi
  if [ "$_want" = 1 ]; then
    fsr_opera_start "$_region" || _rc=$?
    if [ "$_rc" = 0 ]; then rm -f "$FSR_RUN/opera-auto" || _rc=7; fi
  elif [ "$_auto" = 1 ] && [ -f "$FSR_RUN/usque-failopen" ]; then
    fsr_opera_start "$_region" || _rc=$?
    if [ "$_rc" = 0 ]; then
      fsr_opera_owned && fsr_warp_state opera-auto "$_op_pid $_op_start" || _rc=7
    fi
  else
    fsr_opera_stop || _rc=$?
  fi
  if [ "$_rc" = 0 ] && [ "$1" != fallback ]; then fsr_opera_select || _rc=$?; fi
  _published=0
  if [ "$_rc" = 0 ] && [ "$_pending" = 1 ]; then
    if ! fsr_opera_tun_up; then _rc=11
    elif ! fsr_opera_split || ! _via="$(fsr_opera_warp_src)" || ! fsr_opera_service_ready "$_via"; then _rc=10
    elif ! _routed="$(fsr_geo_live)"; then _rc=6
    else
      while IFS= read -r _host; do
        printf '%s\n' "$_routed" | grep -Fxq "$_host" || _rc=9
      done <<EOF
$_requested
EOF
    fi
    if [ "$_rc" = 0 ]; then
      if fsr_restore_file "$FSR_RUN/opera.lock/geo_exit.list" "$FSR_PRESETS/geo_exit.list" 600; then _published=1
      else _rc=7; fi
    fi
  fi
  if [ "$_rc" = 0 ] && { [ "$1" = configure ] || [ "$_pending" = 1 ]; }; then
    fsr_opera_save "$_want" "$_region" "$_auto" "$_scope" || _rc=$?
    if [ "$_rc" = 0 ] && [ "$_want" = 0 ] && { [ "$_auto" = 0 ] || [ ! -f "$FSR_RUN/usque-failopen" ]; }; then
      rm -f "$FSR_RUN/opera-last-reason" "$FSR_RUN/opera-last.log" || true
    fi
  fi
  if [ "$_rc" != 0 ]; then
    if [ "$_published" = 1 ]; then
      if [ -f "$FSR_RUN/opera.lock/previous" ]; then
        fsr_restore_file "$FSR_RUN/opera.lock/previous" "$FSR_PRESETS/geo_exit.list" 600 || return 6
      else
        rm -f "$FSR_PRESETS/geo_exit.list" || return 6
      fi
    fi
    _scope="$OPERA_SCOPE" _pending=0 OPERA_VIA_WARP="$_old_via"
    if [ -n "$_was" ] && { ! fsr_opera_owned || [ "$_op_region" != "$_was" ]; }; then
      fsr_opera_start "$_was" restore || return 6
    elif [ -z "$_was" ]; then
      fsr_opera_stop || return 6
    fi
    if [ "$_was_auto" = 1 ] && fsr_opera_owned; then
      fsr_warp_state opera-auto "$_op_pid $_op_start" || return 6
    elif [ "$_was_auto" = 0 ]; then
      rm -f "$FSR_RUN/opera-auto" || return 6
    fi
    fsr_opera_select || return 6
    if [ "$_keep_tun" = 1 ]; then
      fsr_opera_tun_up && [ "$_op_region" = "$_was" ] || return 6
      if [ "$_rc" = 5 ]; then return 12; fi
    fi
  fi
  return "$_rc"
}

if [ "${0##*/}" = opera-proxy.sh ]; then
  SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
  . "${FSR_LIB:-$SCRIPT_DIR/lib.sh}"
fi
. "${_fsr_lib%/*}/opera-routes.sh"
if [ "${0##*/}" = opera-proxy.sh ]; then
  case "${1:-status}" in
    status|install) fsr_opera_main "$@" ;;
    *)
      fsr_in_operation || fsr_begin_operation || exit 8
      # Keep the manager's opera.lock trap separate from the caller's lock.
      (fsr_opera_main "$@") ;;
  esac
fi
