#!/bin/sh
# Foreground process for the procd "warp" instance. Read transport on each respawn.
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
. "${FSR_LIB:-$SCRIPT_DIR/lib.sh}"
fsr_load_conf
[ "$FSR_PLATFORM" = openwrt ] || exit 1
if [ "$WARP_EXIT_MODE" != auto ]; then
  fsr_usque_managed || exit 1
  . "$FSR_SCRIPTS/warp-country.sh" || exit 1
  fsr_exit_prepare_boot || exit 1
fi
fsr_exec_usque
