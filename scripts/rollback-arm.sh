#!/bin/sh
# FSR 60-second Dead-Man's Switch auto-rollback (v0.2.2: token-bound & preserves original confirmed checkpoint)
# Usage:
#   rollback-arm.sh arm <backup_id> [seconds]   # starts countdown, preserves earliest unconfirmed backup_id, prints arm_token
#   rollback-arm.sh confirm <arm_token>         # cancels countdown ONLY if token matches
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
    # Preserve earliest unconfirmed checkpoint so chained changes roll back to last confirmed state
    orig_bid="$bid"
    if [ -f "$ARM_FILE" ]; then
      prev_bid="$(awk '{print $2}' "$ARM_FILE" 2>/dev/null || echo '')"
      [ -n "$prev_bid" ] && orig_bid="$prev_bid"
    fi
    token="${bid}-$(date +%s 2>/dev/null || echo 1)-$$"
    printf '%s %s\n' "$token" "$orig_bid" > "$ARM_FILE" 2>/dev/null || exit 1
    [ -s "$ARM_FILE" ] || exit 1
    chmod 600 "$ARM_FILE" 2>/dev/null || true
    (
      sleep "$sec"
      if [ -f "$ARM_FILE" ]; then
        cur_tok="$(awk '{print $1}' "$ARM_FILE" 2>/dev/null || echo '')"
        cur_bid="$(awk '{print $2}' "$ARM_FILE" 2>/dev/null || echo '')"
        if [ "$cur_tok" = "$token" ] && [ -n "$cur_bid" ]; then
          rm -f "$ARM_FILE"
          fsr_log "AUTO-ROLLBACK: браузер не подтвердил связь за ${sec}с -> откат к $cur_bid"
          "$SCRIPT_DIR/rollback.sh" "$cur_bid" >/dev/null 2>&1 || true
        fi
      fi
    ) >/dev/null 2>&1 &
    printf '%s\n' "$token"
    ;;
  confirm)
    req_tok="$(printf '%s' "${2:-}" | tr -cd 'A-Za-z0-9_-')"
    [ -n "$req_tok" ] || exit 1
    if [ -f "$ARM_FILE" ]; then
      cur_tok="$(awk '{print $1}' "$ARM_FILE" 2>/dev/null || echo '')"
      if [ "$cur_tok" = "$req_tok" ]; then
        rm -f "$ARM_FILE"
        fsr_log "network change confirmed by initiating browser ($req_tok)"
        exit 0
      else
        exit 2
      fi
    fi
    exit 0
    ;;
  status)
    if [ -f "$ARM_FILE" ]; then
      echo "armed $(cat "$ARM_FILE" 2>/dev/null)"
    else
      echo "idle"
    fi
    ;;
esac
