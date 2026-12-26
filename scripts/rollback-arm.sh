#!/bin/sh
# FSR 60-second Dead-Man's Switch auto-rollback after network changes
# Usage:
#   rollback-arm.sh arm <backup_id> [seconds]   # starts background countdown
#   rollback-arm.sh confirm                     # cancels countdown (browser reached panel!)
#   rollback-arm.sh status                      # prints remaining state
PATH=/opt/sbin:/opt/bin:/usr/sbin:/usr/bin:/sbin:/bin
export PATH

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
. "${FSR_LIB:-$SCRIPT_DIR/lib.sh}"
fsr_ensure_run_dir

ARM_FILE="$FSR_RUN/arm.state"

case "${1:-status}" in
  arm)
    bid="$(printf '%s' "${2:-}" | tr -cd 'A-Za-z0-9_-')"
    sec="${3:-60}"
    case "$sec" in ''|*[!0-9]*) sec=60 ;; esac
    [ -n "$bid" ] || exit 1
    token="${bid}:$(date +%s 2>/dev/null || echo 1):$$"
    printf '%s\n' "$token" > "$ARM_FILE"
    chmod 600 "$ARM_FILE" 2>/dev/null || true
    (
      sleep "$sec"
      if [ -f "$ARM_FILE" ] && [ "$(cat "$ARM_FILE" 2>/dev/null)" = "$token" ]; then
        rm -f "$ARM_FILE"
        fsr_log "AUTO-ROLLBACK: браузер не подтвердил связь за ${sec}с -> откат к $bid"
        "$SCRIPT_DIR/rollback.sh" "$bid" >/dev/null 2>&1 || true
      fi
    ) >/dev/null 2>&1 &
    ;;
  confirm)
    if [ -f "$ARM_FILE" ]; then
      rm -f "$ARM_FILE"
      fsr_log "network change confirmed by browser (auto-rollback disarmed)"
    fi
    ;;
  status)
    if [ -f "$ARM_FILE" ]; then
      echo "armed $(cat "$ARM_FILE" 2>/dev/null)"
    else
      echo "idle"
    fi
    ;;
esac
