#!/bin/sh
# FSR safe rollback script (hardened v0.2: prevents .. traversal, verifies canonical path, restores services)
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
  cp -f "$src/fsr.conf" "$FSR_CONF" && chmod 600 "$FSR_CONF" 2>/dev/null || ERR=1
fi
if [ -d "$src/presets" ]; then
  mkdir -p "$FSR_PRESETS"
  cp -f "$src/presets"/*.list "$FSR_PRESETS/" 2>/dev/null || true
fi
if [ -d "$src/usque" ]; then
  mkdir -p /opt/etc/usque
  cp -f "$src/usque"/* /opt/etc/usque/ 2>/dev/null || true
  [ -f /opt/etc/usque/config.json ] && chmod 600 /opt/etc/usque/config.json 2>/dev/null || true
  chmod +x /opt/etc/usque/*.sh 2>/dev/null || true
fi
S97_RESTORED=0
if [ -f "$src/S97usque" ]; then
  cp -f "$src/S97usque" /opt/etc/init.d/S97usque && chmod +x /opt/etc/init.d/S97usque 2>/dev/null && S97_RESTORED=1 || ERR=1
fi
if [ -f "$src/lighttpd.conf" ]; then
  cp -f "$src/lighttpd.conf" /opt/etc/fsr/lighttpd.conf && chmod 600 /opt/etc/fsr/lighttpd.conf 2>/dev/null || true
fi
if [ -f "$src/fsr-smartdns.conf" ]; then
  cp -f "$src/fsr-smartdns.conf" "$FSR_ETC/smartdns.conf" && chmod 600 "$FSR_ETC/smartdns.conf" 2>/dev/null || ERR=1
fi
[ -f "$src/d2k.config" ] && [ -d /opt/d2k ] && cp -f "$src/d2k.config" /opt/d2k/config

# Reload restored config and re-apply network & panel state honestly
fsr_load_conf
if [ "$S97_RESTORED" = "1" ] && [ -x /opt/etc/init.d/S97usque ]; then
  /opt/etc/init.d/S97usque restart >/dev/null 2>&1 || ERR=1
elif ip link show "${USQUE_IFACE:-usque0}" 2>/dev/null | grep -q 'UP'; then
  /opt/share/fsr/scripts/routes-sync.sh up >/dev/null 2>&1 || ERR=1
elif [ -x /opt/etc/init.d/S97usque ]; then
  /opt/etc/init.d/S97usque restart >/dev/null 2>&1 || ERR=1
fi
if [ -x /opt/share/fsr/scripts/smartdns-sync.sh ]; then
  /opt/share/fsr/scripts/smartdns-sync.sh apply >/dev/null 2>&1 || ERR=1
fi
if [ "${FSR_PORT:-8095}" != "$OLD_PORT" ]; then
  LAN_IP="$(fsr_detect_lan_ip)"
  if [ -f /opt/etc/fsr/lighttpd.conf.template ]; then
    fsr_ensure_run_dir
    sed -e "s|__LAN_IP__|${LAN_IP}|g" -e "s|__FSR_PORT__|${FSR_PORT:-8095}|g" \
      /opt/etc/fsr/lighttpd.conf.template > "$FSR_RUN/lighttpd.rb.$$" && \
      chmod 600 "$FSR_RUN/lighttpd.rb.$$" && mv "$FSR_RUN/lighttpd.rb.$$" /opt/etc/fsr/lighttpd.conf
  fi
  [ -x /opt/etc/init.d/S96fsr ] && (sleep 1; /opt/etc/init.d/S96fsr restart >/dev/null 2>&1) &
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
