#!/bin/sh
# FSR safe rollback script (supports specific backup id or latest/initial)
PATH=/opt/sbin:/opt/bin:/usr/sbin:/usr/bin:/sbin:/bin
export PATH

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
. "${FSR_LIB:-$SCRIPT_DIR/lib.sh}"

req="${1:-}"
src=""
if [ -n "$req" ]; then
  # Sanitize backup ID (prevent path traversal)
  clean_id="$(printf '%s' "$req" | tr -cd 'A-Za-z0-9._-')"
  if [ -n "$clean_id" ] && [ -d "$FSR_BACKUP/$clean_id" ]; then
    src="$FSR_BACKUP/$clean_id"
  fi
else
  if [ -L "$FSR_BACKUP/latest" ] && [ -d "$FSR_BACKUP/latest" ]; then
    src="$FSR_BACKUP/latest"
  elif [ -f "$FSR_BACKUP/latest.path" ]; then
    src="$(cat "$FSR_BACKUP/latest.path")"
  elif [ -d "$FSR_BACKUP/initial" ]; then
    src="$FSR_BACKUP/initial"
  fi
fi

if [ -z "$src" ] || [ ! -d "$src" ]; then
  echo "Точка отката не найдена." >&2
  exit 1
fi

[ -f "$src/fsr.conf" ] && cp -f "$src/fsr.conf" "$FSR_CONF"
if [ -d "$src/presets" ]; then
  mkdir -p "$FSR_PRESETS"
  cp -f "$src/presets"/*.list "$FSR_PRESETS/" 2>/dev/null || true
fi
if [ -d "$src/usque" ]; then
  mkdir -p /opt/etc/usque
  cp -f "$src/usque"/* /opt/etc/usque/ 2>/dev/null || true
  chmod +x /opt/etc/usque/*.sh 2>/dev/null || true
fi
if [ -d "$src/smartdns" ] && [ -d /opt/etc/smartdns ]; then
  cp -f "$src/smartdns"/*.conf /opt/etc/smartdns/ 2>/dev/null || true
fi
[ -f "$src/d2k.config" ] && [ -d /opt/d2k ] && cp -f "$src/d2k.config" /opt/d2k/config

# Re-sync routes gently without dropping live usque0 if already up
if ip link show "${USQUE_IFACE:-usque0}" >/dev/null 2>&1; then
  /opt/share/fsr/scripts/routes-sync.sh up >/dev/null 2>&1 || true
elif [ -x /opt/etc/init.d/S97usque ]; then
  /opt/etc/init.d/S97usque restart >/dev/null 2>&1 || true
fi
if [ -x /opt/etc/init.d/S50smartdns ] && pidof smartdns >/dev/null 2>&1; then
  /opt/etc/init.d/S50smartdns restart >/dev/null 2>&1 || true
fi

_lbl="$(basename "$src")"
fsr_log "rollback restored from $_lbl"
echo "Восстановлена точка отката: $_lbl"
