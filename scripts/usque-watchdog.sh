#!/bin/sh
# FSR lightweight WARP MASQUE (usque0) self-healing watchdog with auto H3 -> H2 fallback (Fail-Open safe)
PATH=/opt/sbin:/opt/bin:/usr/sbin:/usr/bin:/sbin:/bin
export PATH

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
. "${FSR_LIB:-$SCRIPT_DIR/lib.sh}"
fsr_load_conf

[ "${WARP_WATCHDOG:-1}" = "1" ] || exit 0
[ -x /opt/etc/init.d/S97usque ] || exit 0

IFACE="${USQUE_IFACE:-usque0}"
FAIL_FILE="/tmp/fsr-usque-fails"
MODE_FILE="/tmp/fsr-usque-mode"

check_ok() {
  pidof usque >/dev/null 2>&1 || return 1
  ip link show "$IFACE" >/dev/null 2>&1 || return 1
  if command -v curl >/dev/null 2>&1; then
    code="$(curl --interface "$IFACE" -s -o /dev/null -w '%{http_code}' -m 5 https://www.youtube.com/generate_204 2>/dev/null || echo 000)"
    [ "$code" = "204" ] || return 1
  fi
  return 0
}

if check_ok; then
  rm -f "$FAIL_FILE"
  exit 0
fi

fails="$(cat "$FAIL_FILE" 2>/dev/null || echo 0)"
case "$fails" in ''|*[!0-9]*) fails=0 ;; esac
fails=$((fails + 1))
echo "$fails" > "$FAIL_FILE"

if [ "$fails" -ge 2 ]; then
  if [ "${USQUE_TRANSPORT:-auto}" = "auto" ]; then
    cur_mode="$(cat "$MODE_FILE" 2>/dev/null || echo h3)"
    if [ "$cur_mode" = "h2" ]; then
      echo "h3" > "$MODE_FILE"
      fsr_log "watchdog: $IFACE не отвечает на HTTP/2 ($fails подряд) — пробую вернуться на HTTP/3 (QUIC)"
    else
      echo "h2" > "$MODE_FILE"
      fsr_log "watchdog: $IFACE не отвечает на HTTP/3 ($fails подряд) — автопереход на HTTP/2 (TCP/TLS 1.3)"
    fi
  else
    fsr_log "watchdog: $IFACE не отвечает ($fails подряд) — мягкий перезапуск S97usque (Fail-Open активен)"
  fi
  /opt/etc/init.d/S97usque restart >/dev/null 2>&1 || true
  rm -f "$FAIL_FILE"
fi
