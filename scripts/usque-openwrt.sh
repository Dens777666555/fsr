#!/bin/sh
# Foreground process for the procd "warp" instance. Read transport on each respawn.
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
. "${FSR_LIB:-$SCRIPT_DIR/lib.sh}"
fsr_load_conf
[ "$FSR_PLATFORM" = openwrt ] || exit 1
fsr_exec_usque
