#!/bin/sh
# FSR safe rollback script (hardened v0.3: prevents .. traversal, verifies canonical path, restores services)
PATH=/opt/sbin:/opt/bin:/usr/sbin:/usr/bin:/sbin:/bin
export PATH

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
. "${FSR_LIB:-$SCRIPT_DIR/lib.sh}"

req="${1:-}"
src=""
if [ -n "$req" ]; then
  # Strictly disallow path traversal (., .., slashes)
  case "$req" in
    .|..|*/*|*..*|*\\*)
      echo "Некорректный идентификатор точки отката." >&2
      exit 1
      ;;
  esac
  clean_id="$(printf '%s' "$req" | tr -cd 'A-Za-z0-9_-')"
  if [ -n "$clean_id" ] && [ "$clean_id" = "$req" ] && [ -d "$FSR_BACKUP/$clean_id" ]; then
    # Verify canonical path stays inside FSR_BACKUP
    canon_base="$(cd "$FSR_BACKUP" 2>/dev/null && pwd -P)"
    canon_src="$(cd "$FSR_BACKUP/$clean_id" 2>/dev/null && pwd -P)"
    case "$canon_src" in
      "$canon_base"/*) src="$canon_src" ;;
      *) echo "Запрещённый путь точки отката." >&2; exit 1 ;;
    esac
  fi
else
  if [ -L "$FSR_BACKUP/latest" ] && [ -d "$FSR_BACKUP/latest" ]; then
    src="$(cd "$FSR_BACKUP/latest" 2>/dev/null && pwd -P)"
  elif [ -f "$FSR_BACKUP/latest.path" ]; then
    cand="$(cat "$FSR_BACKUP/latest.path" 2>/dev/null)"
    canon_base="$(cd "$FSR_BACKUP" 2>/dev/null && pwd -P)"
    [ -d "$cand" ] && canon_src="$(cd "$cand" 2>/dev/null && pwd -P)"
    case "${canon_src:-}" in "$canon_base"/*) src="$canon_src" ;; esac
  elif [ -d "$FSR_BACKUP/initial" ]; then
    src="$FSR_BACKUP/initial"
  fi
fi

if [ -z "$src" ] || [ ! -d "$src" ]; then
  echo "Точка отката не найдена." >&2
  exit 1
fi

ERR=0
OLD_PORT="${FSR_PORT:-8095}"
[ -r "$FSR_CONF" ] && { fsr_load_conf; OLD_PORT="${FSR_PORT:-8095}"; }

if [ -f "$src/fsr.conf" ]; then
  fsr_restore_file "$src/fsr.conf" "$FSR_CONF" 600 || ERR=1
fi
if [ -d "$src/presets" ]; then
  mkdir -p "$FSR_PRESETS"
  for _f in "$src/presets"/*.list; do
    [ -f "$_f" ] || continue
    fsr_restore_file "$_f" "$FSR_PRESETS/$(basename "$_f")" 644 || ERR=1
  done
fi
if [ "$FSR_PLATFORM" != openwrt ] && [ -d "$src/usque" ]; then
  mkdir -p /opt/etc/usque
  for _f in "$src/usque"/*; do
    [ -f "$_f" ] || continue
    _name="$(basename "$_f")"
    _mode=644
    case "$_name" in
      config.json) _mode=600 ;;
      *.sh) _mode=755 ;;
    esac
    fsr_restore_file "$_f" "/opt/etc/usque/$_name" "$_mode" || ERR=1
  done
fi
S97_RESTORED=0
if [ "$FSR_PLATFORM" != openwrt ] && [ -f "$src/S97usque" ]; then
  if fsr_restore_file "$src/S97usque" /opt/etc/init.d/S97usque 755; then S97_RESTORED=1; else ERR=1; fi
fi
if [ "$FSR_PLATFORM" != openwrt ] && [ -f "$src/lighttpd.conf" ]; then
  fsr_restore_file "$src/lighttpd.conf" "$FSR_ETC/lighttpd.conf" 600 || ERR=1
fi
if [ -f "$src/fsr-smartdns.conf" ]; then
  fsr_restore_file "$src/fsr-smartdns.conf" "$FSR_ETC/smartdns.conf" 600 || ERR=1
fi

# Reload restored config and re-apply network & panel state honestly
fsr_load_conf
"$FSR_SCRIPTS/opera-proxy.sh" apply >/dev/null 2>&1 || ERR=1
if [ "$FSR_PLATFORM" = openwrt ] && fsr_usque_managed; then
  fsr_restart_usque >/dev/null 2>&1 || ERR=1
elif [ "$S97_RESTORED" = "1" ] && [ -x /opt/etc/init.d/S97usque ]; then
  /opt/etc/init.d/S97usque restart >/dev/null 2>&1 || ERR=1
elif ip link show "${USQUE_IFACE:-usque0}" 2>/dev/null | grep -q 'UP'; then
  "$FSR_SCRIPTS/routes-sync.sh" up >/dev/null 2>&1 || ERR=1
elif [ "$FSR_PLATFORM" != openwrt ] && [ -x /opt/etc/init.d/S97usque ]; then
  /opt/etc/init.d/S97usque restart >/dev/null 2>&1 || ERR=1
fi
if [ -x "$FSR_SCRIPTS/smartdns-sync.sh" ]; then
  "$FSR_SCRIPTS/smartdns-sync.sh" apply >/dev/null 2>&1 || ERR=1
fi
if [ "${FSR_PORT:-8095}" != "$OLD_PORT" ]; then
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
