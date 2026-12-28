#!/bin/sh
# FSR 60-second Dead-Man's Switch auto-rollback (v0.3, token-bound & preserves original confirmed checkpoint)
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
    guard="${4:-}"
    case "$guard" in ''|awg) ;; *) exit 1 ;; esac
    case "$sec" in ''|*[!0-9]*) sec=60 ;; esac
    [ -n "$bid" ] || exit 1
    [ ! -d "$ARM_FILE" ] && [ ! -L "$ARM_FILE" ] || exit 1
    # Preserve earliest unconfirmed checkpoint so chained changes roll back to last confirmed state
    orig_bid="$bid"
    if [ -f "$ARM_FILE" ]; then
      # Never supersede an AWG trial with an ordinary browser confirmation.
      [ -z "$guard" ] && [ "$(awk '{print $3}' "$ARM_FILE")" != awg ] || exit 1
      prev_bid="$(awk '{print $2}' "$ARM_FILE" 2>/dev/null || echo '')"
      [ -n "$prev_bid" ] && orig_bid="$prev_bid"
    fi
    token="${bid}-$(date +%s 2>/dev/null || echo 1)-$$"
    (umask 077; printf '%s %s%s\n' "$token" "$orig_bid" "${guard:+ $guard}" > "$ARM_FILE.$$") &&
      mv -f "$ARM_FILE.$$" "$ARM_FILE" || { rm -f "$ARM_FILE.$$"; exit 1; }
    if [ ! -f "$ARM_FILE" ] || [ -L "$ARM_FILE" ] || [ "$(awk '{print $1}' "$ARM_FILE" 2>/dev/null || echo '')" != "$token" ]; then
      exit 1
    fi
    (
      sleep "$sec"
      # A confirmation or a newer timer can cancel this one while an update
      # owns the lock. Re-read the token after acquiring it, before rollback.
      while read -r cur_tok cur_bid cur_guard < "$ARM_FILE" && [ "$cur_tok" = "$token" ]; do
        if fsr_update_lock; then
          trap 'fsr_update_unlock' 0
          trap 'exit 1' HUP INT TERM
          if read -r cur_tok cur_bid cur_guard < "$ARM_FILE" && [ "$cur_tok" = "$token" ] &&
             [ -n "$cur_bid" ] && rm "$ARM_FILE"; then
            fsr_log "AUTO-ROLLBACK: браузер не подтвердил связь за ${sec}с -> откат к $cur_bid"
            "$SCRIPT_DIR/rollback.sh" "$cur_bid" "$cur_guard" || exit 1
          fi
          exit 0
        fi
        sleep 1
      done
    ) </dev/null >/dev/null 2>&1 &
    printf '%s\n' "$token"
    ;;
  confirm)
    req_tok="$(printf '%s' "${2:-}" | tr -cd 'A-Za-z0-9_-')"
    [ -n "$req_tok" ] || exit 1
    if [ -f "$ARM_FILE" ] && [ ! -L "$ARM_FILE" ]; then
      read -r cur_tok cur_bid cur_guard < "$ARM_FILE" || exit 1
      if [ "$cur_tok" = "$req_tok" ]; then
        if [ "$cur_guard" = awg ]; then
          fsr_load_conf
          fsr_awg_ready && fsr_route_active "$(fsr_route_iface)" || exit 2
          [ "$(awk '{print $1}' "$ARM_FILE")" = "$req_tok" ] || exit 2
        fi
        rm "$ARM_FILE" 2>/dev/null || exit 2
        fsr_log "network change confirmed by initiating browser ($req_tok)"
        exit 0
      else
        exit 2
      fi
    fi
    exit 1
    ;;
  status)
    if [ -f "$ARM_FILE" ]; then
      echo "armed $(cat "$ARM_FILE" 2>/dev/null)"
    else
      echo "idle"
    fi
    ;;
esac
