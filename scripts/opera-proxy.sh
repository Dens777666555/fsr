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
  for _op_exec in "$FSR_SBIN/opera-proxy" "$FSR_BIN/opera-proxy"; do
    if [ "$_op_args" = "$(printf '%s\n' "$_op_exec" -bind-address 127.0.0.1:18080 -country "$_op_region")" ]; then
      _op_socks=0
      return 0
    elif [ "$_op_args" = "$(printf '%s\n' "$_op_exec" -socks-mode -bind-address 127.0.0.1:18080 -country "$_op_region")" ]; then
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
  # 18080 = 0x46A0. Accept both little-endian and big-endian Linux /proc.
  _op_inode="$(awk '$2 ~ /^(0100007F|7F000001):46A0$/ && $4=="0A" {print $10; exit}' /proc/net/tcp 2>/dev/null)"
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
      [ "$_hev_wait" -lt 5 ] || return 6
      sleep 1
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
  ) </dev/null >/dev/null 2>&1 &
  _hev_child=$!
  _hev_ticks="$(fsr_opera_stamp "$_hev_child")" || _hev_ticks=""
  if [ -z "$_hev_ticks" ] ||
     ! printf '%s %s\n' "$_hev_ticks" "$_hev_real" > "$FSR_RUN/opera-tun.owner" ||
     ! printf '%s\n' "$_hev_child" > "$FSR_RUN/opera-tun.pid"; then
    # Direct child, never a PID fetched from disk.
    kill -TERM "$_hev_child" 2>/dev/null || true
    return 5
  fi
  for _hev_try in 1 2 3 4 5; do
    sleep 1
    fsr_opera_tun_up && return 0
    fsr_hev_owned || break
  done
  return 5
}

fsr_opera_tun_free() (
  # Do not assign a duplicate router address or attach to an existing TUN.
  if ip link show opera0 >/dev/null 2>&1; then exit 1; fi
  addresses="$(ip -4 addr show 2>/dev/null)" || exit 1
  printf '%s\n' "$addresses" | awk '$1=="inet" && $2 ~ /^172\.16\.0\.3(\/|$)/ {busy=1} END{exit busy+0}'
)

fsr_opera_supports_socks() (
  cd "$FSR_RUN/opera" || exit 1
  # Some firmware provides the applet without a standalone timeout symlink.
  if command -v timeout >/dev/null 2>&1; then set -- timeout 3
  else set -- busybox timeout 3; fi
  "$@" env -i PATH="$PATH" HOME="$FSR_RUN/opera" "$_op_bin" -h </dev/null 2>&1 |
    awk '$1=="-socks-mode" {ok=1} END{exit !ok}'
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
  printf '"tun_installed":%s,"tun_up":%s,"tun_iface":"opera0","mode":"%s"}' \
    "$_op_tun_installed" "$_op_tun_up" "$_op_mode"
}

fsr_opera_stop() {
  if [ "$(fsr_route_iface)" = opera0 ]; then
    "$FSR_SCRIPTS/routes-sync.sh" down opera0 || return 6
  fi
  fsr_hev_stop || return 6
  if fsr_opera_owned; then
    kill -TERM "$_op_pid" 2>/dev/null || { ! fsr_opera_owned || return 6; }
    _op_wait=0
    while fsr_opera_owned; do
      [ "$_op_wait" -lt 5 ] || return 6
      sleep 1
      _op_wait=$((_op_wait + 1))
    done
  fi
  # An old PID may now belong to an unrelated process. Never signal it.
  rm -f "$FSR_RUN/opera-proxy.pid" "$FSR_RUN/opera-proxy.owner" "$FSR_RUN/opera-auto" || return 6
}

# Route only verified SOCKS + HEV pairs. A plain listener is never a route.
# The watchdog makes its own explicit selection for the fallback command.
fsr_opera_select() {
  if fsr_opera_tun_up; then
    if [ "$(fsr_route_iface)" = opera0 ] && fsr_route_active opera0; then return 0; fi
    _restore_warp=0
    if [ "$_was_iface" = "$USQUE_IFACE" ] && fsr_route_active "$USQUE_IFACE"; then _restore_warp=1; fi
    if ! "$FSR_SCRIPTS/routes-sync.sh" up opera0; then
      if [ "$_restore_warp" = 1 ] && [ ! -f "$FSR_RUN/usque-failopen" ]; then
        "$FSR_SCRIPTS/routes-sync.sh" up "$USQUE_IFACE" || fsr_log "Opera: could not restore WARP routes"
      fi
      return 6
    fi
  elif [ "$_was_iface" = opera0 ] && [ ! -f "$FSR_RUN/usque-failopen" ] && fsr_warp_link_up "$USQUE_IFACE"; then
    "$FSR_SCRIPTS/routes-sync.sh" up "$USQUE_IFACE" || return 6
  fi
}

fsr_opera_start() {
  fsr_opera_binary || return 3
  _op_real="$(readlink -f "$_op_bin")" || return 3
  if fsr_opera_owned && [ "$_op_region" = "$1" ] && fsr_opera_listening "$_op_pid"; then
    if [ "$_op_socks" = 0 ] || fsr_hev_ready; then return 0; fi
  fi
  fsr_opera_stop || return 6
  if awk '$2 ~ /^(00000000|0100007F|7F000001):46A0$/ && $4=="0A" {found=1} END{exit !found}' /proc/net/tcp 2>/dev/null; then
    return 4
  fi
  [ ! -L "$FSR_RUN/opera" ] && mkdir -p "$FSR_RUN/opera" || return 5
  if fsr_hev_binary && fsr_opera_tun_free && fsr_opera_supports_socks; then
    if fsr_opera_launch "$1" -socks-mode && fsr_opera_tun_free && fsr_hev_start; then return 0; fi
    fsr_opera_stop || return 6
    fsr_log "Opera: tunnel startup failed, falling back to local HTTP"
  fi
  fsr_opera_launch "$1"
}

fsr_opera_launch() {
  # Keep any proxy working files private and outside the web root.
  (
    trap '' HUP
    cd "$FSR_RUN/opera" || exit 1
    _country="$1"; shift
    exec env -i PATH="$PATH" HOME="$FSR_RUN/opera" "$_op_bin" "$@" -bind-address 127.0.0.1:18080 -country "$_country"
  ) </dev/null >/dev/null 2>&1 &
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
  while [ "$_op_try" -lt 12 ]; do
    sleep 1
    fsr_opera_owned || break
    if fsr_opera_listening "$_op_pid"; then return 0; fi
    _op_try=$((_op_try + 1))
  done
  fsr_opera_stop || return 6
  return 5
}

fsr_opera_save() {
  [ -f "$FSR_CONF" ] && [ ! -L "$FSR_CONF" ] || return 7
  _op_tmp="$(mktemp "$FSR_CONF.opera.XXXXXX")" || return 7
  awk -v enabled="$1" -v region="$2" -v auto="$3" '
    !/^[[:space:]]*(OPERA_ENABLED|OPERA_REGION|OPERA_AUTO_FALLBACK)[[:space:]]*=/ {print}
    END {
      print "OPERA_ENABLED=\"" enabled "\""; print "OPERA_REGION=\"" region "\""
      print "OPERA_AUTO_FALLBACK=\"" auto "\""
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
  trap 'rmdir "$FSR_RUN/opera.lock" 2>/dev/null || true' 0
  trap 'exit 1' HUP INT TERM
  fsr_load_conf
  _auto="$OPERA_AUTO_FALLBACK"
  _was_iface="$(fsr_route_iface)"
  case "$1" in
    start) _want=1; _region="${2:-$OPERA_REGION}" ;;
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
    configure) _want="${2:-}"; _region="${3:-}"; _auto="${4:-$_auto}" ;;
    *) return 2 ;;
  esac
  case "$_want:$_auto" in [01]:[01]) ;; *) return 2 ;; esac
  case "$_region" in EU|AM|AS) ;; *) return 2 ;; esac
  _was=""; _was_auto=0
  if fsr_opera_owned; then
    _was="$_op_region"
    if fsr_opera_auto_owned; then _was_auto=1; fi
  fi
  _rc=0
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
  if [ "$_rc" = 0 ] && [ "$1" = configure ]; then
    fsr_opera_save "$_want" "$_region" "$_auto" || _rc=$?
  fi
  if [ "$_rc" != 0 ]; then
    if [ -n "$_was" ] && { ! fsr_opera_owned || [ "$_op_region" != "$_was" ]; }; then
      fsr_opera_start "$_was" || return 6
    elif [ -z "$_was" ]; then
      fsr_opera_stop || return 6
    fi
    if [ "$_was_auto" = 1 ] && fsr_opera_owned; then
      fsr_warp_state opera-auto "$_op_pid $_op_start" || return 6
    elif [ "$_was_auto" = 0 ]; then
      rm -f "$FSR_RUN/opera-auto" || return 6
    fi
    fsr_opera_select || return 6
  fi
  return "$_rc"
}

if [ "${0##*/}" = opera-proxy.sh ]; then
  SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
  . "${FSR_LIB:-$SCRIPT_DIR/lib.sh}"
  case "${1:-status}" in
    status|install) fsr_opera_main "$@" ;;
    *)
      fsr_in_operation || fsr_begin_operation || exit 8
      # Keep the manager's opera.lock trap separate from the caller's lock.
      (fsr_opera_main "$@") ;;
  esac
fi
