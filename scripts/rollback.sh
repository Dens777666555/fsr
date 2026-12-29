#!/bin/sh
# FSR safe rollback script (hardened v0.3: prevents .. traversal, verifies canonical path, restores services)
PATH=/opt/sbin:/opt/bin:/usr/sbin:/usr/bin:/sbin:/bin
export PATH

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
. "${FSR_LIB:-$SCRIPT_DIR/lib.sh}"

req="${1:-}"
base="$(cd "$FSR_BACKUP" 2>/dev/null && pwd -P)" || exit 1
if [ -n "$req" ]; then
  case "$req" in *[!A-Za-z0-9_-]*) echo "Некорректный идентификатор точки отката." >&2; exit 1 ;; esac
  candidate="$base/$req"
elif [ -f "$base/latest.path" ] && [ ! -L "$base/latest.path" ]; then
  candidate="$(cat "$base/latest.path")" || exit 1
elif [ -L "$base/latest" ]; then
  candidate="$base/latest"
else
  candidate="$base/initial"
fi
src="$(cd "$candidate" 2>/dev/null && pwd -P)" || { echo "Точка отката не найдена." >&2; exit 1; }
if [ "${src%/*}" != "$base" ] || ! fsr_snapshot_valid "$src" || [ -L "$FSR_PRESETS" ]; then
  echo "Точка отката неполна или повреждена." >&2
  exit 1
fi

ERR=0
OLD_PORT="${FSR_PORT:-8095}"
[ -r "$FSR_CONF" ] && { fsr_load_conf; OLD_PORT="${FSR_PORT:-8095}"; }

# Detach using the old port, interface and receipt before replacing them.
# The final apply may reattach only if the restored mode is healthy and local.
if [ -e "$FSR_RUN/dns.watch" ] || [ -e "$FSR_RUN/dns.rules" ] || [ -e "$FSR_ETC/dnsmasq.before-lan" ]; then
  "$FSR_SCRIPTS/smartdns-sync.sh" stop || exit 1
fi
fsr_restore_file "$src/fsr.conf" "$FSR_CONF" 600 || exit 1
if [ -d "$src/presets" ]; then
  mkdir -p "$FSR_PRESETS" || exit 1
  for _f in "$src/presets"/*.list; do
    [ -e "$_f" ] || continue
    _mode=644
    [ "${_f##*/}" != geo_exit.list ] || _mode=600
    fsr_restore_file "$_f" "$FSR_PRESETS/${_f##*/}" "$_mode" || exit 1
  done
  # Only prune routes after all lists in the saved set have been restored.
  for _f in "$FSR_PRESETS"/*.list; do
    [ -f "$_f" ] || continue
    [ -f "$src/presets/${_f##*/}" ] || rm -f "$_f" || exit 1
  done
fi

# Neither old snapshots nor a separately installed tunnel confer ownership.
# Never roll an old wrapper with unchecked PID handling back into service.
if fsr_usque_owned && [ -f "$src/manifest" ] && [ ! -d "$src/takeover" ]; then
  if [ -f "$src/warp-exit.files" ]; then
    for _name in warp-donor.wg warp-donor.env; do
      [ ! -L "$FSR_ETC/$_name" ] || exit 1
      if [ -f "$src/$_name" ]; then
        fsr_restore_file "$src/$_name" "$FSR_ETC/$_name" 600 || exit 1
      else
        rm -f "$FSR_ETC/$_name" || exit 1
      fi
    done
  fi
  if [ -d "$src/usque" ]; then
    mkdir -p "$FSR_USQUE_DIR" || exit 1
    for _name in config.json awg.json routes.sh on-connect.sh on-disconnect.sh; do
      [ -f "$src/usque/$_name" ] || continue
      _mode=700
      case "$_name" in
        config.json|awg.json) [ ! -L "$FSR_USQUE_DIR/$_name" ] || exit 1; _mode=600 ;;
      esac
      fsr_restore_file "$src/usque/$_name" "$FSR_USQUE_DIR/$_name" "$_mode" || exit 1
    done
  fi
  if [ "$FSR_PLATFORM" = keenetic_entware ] && [ -f "$src/S97usque" ] &&
     grep -qx '# Managed by FSR' "$src/S97usque"; then
    fsr_restore_file "$src/S97usque" /opt/etc/init.d/S97usque 755 || exit 1
  fi
fi
if [ "$FSR_PLATFORM" != openwrt ] && [ -f "$src/lighttpd.conf" ]; then
  fsr_restore_file "$src/lighttpd.conf" "$FSR_ETC/lighttpd.conf" 600 || ERR=1
fi
if [ -f "$src/fsr-smartdns.conf" ]; then
  fsr_restore_file "$src/fsr-smartdns.conf" "$FSR_ETC/smartdns.conf" 600 || ERR=1
fi

# DNS answers are temporary. Never reuse mappings from the superseded list.
rm -f "$FSR_RUN/geo-resolved" || exit 1

# Reload restored config and re-apply network & panel state honestly
fsr_load_conf
"$FSR_SCRIPTS/opera-proxy.sh" apply >/dev/null 2>&1 || ERR=1
if fsr_usque_managed; then
  # The AWG trial leaves the previous transient MASQUE selection intact,
  # including an automatic H2 fallback and a known working SNI.
  if [ "${2:-}" != awg ]; then
    rm -f "$FSR_RUN/usque-candidate" "$FSR_RUN/usque-mode" "$FSR_RUN/usque-sni" \
      "$FSR_RUN/warp-exit-failed" || ERR=1
  fi
  rm -f "$FSR_RUN/usque-fails" "$FSR_RUN/warp-probe.json" "$FSR_RUN/awg-failed" \
    "$FSR_RUN/usque-loc" || ERR=1
  fsr_restart_usque >/dev/null 2>&1 || ERR=1
fi
if [ "$(fsr_route_iface)" = opera0 ] || ! fsr_usque_managed; then
  if fsr_warp_link_up "$(fsr_route_iface)"; then
    "$FSR_SCRIPTS/routes-sync.sh" up >/dev/null 2>&1 || ERR=1
  else
    "$FSR_SCRIPTS/routes-sync.sh" down >/dev/null 2>&1 || ERR=1
  fi
fi
if [ -x "$FSR_SCRIPTS/smartdns-sync.sh" ]; then
  "$FSR_SCRIPTS/smartdns-sync.sh" apply >/dev/null 2>&1 || ERR=1
fi
if [ "${FSR_PORT:-8095}" != "$OLD_PORT" ]; then
  if [ "$FSR_PLATFORM" = openwrt ] && [ -f "$FSR_SHARE/luci.sha256" ]; then
    . "$FSR_SCRIPTS/luci.sh"
    fsr_luci_sync "$FSR_PORT" || ERR=1
  fi
  LAN_IP="$(fsr_detect_lan_ip)"
  if [ "$FSR_PLATFORM" != openwrt ] && [ -f "$FSR_ETC/lighttpd.conf.template" ]; then
    if fsr_ensure_run_dir && _conf="$(mktemp "$FSR_RUN/lighttpd.XXXXXX")"; then
      sed -e "s|__LAN_IP__|$LAN_IP|g" -e "s|__FSR_PORT__|${FSR_PORT:-8095}|g" \
        "$FSR_ETC/lighttpd.conf.template" > "$_conf" &&
        fsr_restore_file "$_conf" "$FSR_ETC/lighttpd.conf" 600 || ERR=1
      rm -f "$_conf"
    else
      ERR=1
    fi
  fi
  [ -x "$FSR_INIT" ] && (sleep 1; "$FSR_INIT" restart >/dev/null 2>&1) &
fi

_lbl="$(basename "$src")"
if [ "$ERR" = "0" ]; then
  fsr_log "rollback restored from $_lbl (OK)"
  echo "Восстановлена точка отката: $_lbl"
  exit 0
else
  fsr_log "rollback from $_lbl completed with warnings"
  echo "Восстановлена точка $_lbl (с предупреждениями — проверьте журнал)"
  exit 1
fi
