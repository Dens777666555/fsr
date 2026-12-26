#!/bin/sh
# Foreground process for the procd "warp" instance. Read transport on each respawn.
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
. "${FSR_LIB:-$SCRIPT_DIR/lib.sh}"
fsr_load_conf
[ "$FSR_PLATFORM" = openwrt ] && fsr_usque_managed && fsr_valid_ifname "$USQUE_IFACE" || exit 1
export GOMEMLIMIT="${GOMEMLIMIT_MB}MiB"
umask 077
cd "$FSR_USQUE_DIR" || exit 1
set -- -c "$FSR_USQUE_DIR/config.json" nativetun -n "$USQUE_IFACE" -S --always-reconnect \
  --on-connect "$FSR_USQUE_DIR/on-connect.sh" --on-disconnect "$FSR_USQUE_DIR/on-disconnect.sh"
if [ "$USQUE_TRANSPORT" = h2 ] ||
   { [ "$USQUE_TRANSPORT" = auto ] && [ "$(cat "$FSR_RUN/usque-mode" 2>/dev/null)" = h2 ]; }; then
  set -- "$@" --http2
fi
exec "$FSR_USQUE_BIN" "$@"
