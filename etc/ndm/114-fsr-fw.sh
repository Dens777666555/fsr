#!/bin/sh
# NDM netfilter hook for FSR: re-applies MASQUE forwarding/NAT rules when Keenetic reloads iptables.
# shellcheck disable=SC2154
case "${table:-}" in
  filter|nat|mangle)
    FSR_LIB=/opt/share/fsr/scripts/lib.sh
    [ -r "$FSR_LIB" ] || exit 0
    . "$FSR_LIB"
    fsr_begin_operation || exit 0
    "$FSR_SCRIPTS/routes-sync.sh" fw >/dev/null 2>&1 || exit 1 ;;
esac
exit 0
