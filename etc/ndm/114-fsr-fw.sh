#!/bin/sh
# NDM netfilter hook for FSR: re-applies MASQUE forwarding/NAT rules when Keenetic reloads iptables.
# shellcheck disable=SC2154
if [ "$table" = "filter" ] || [ "$table" = "nat" ] || [ "$table" = "mangle" ]; then
  [ -x /opt/share/fsr/scripts/routes-sync.sh ] && /opt/share/fsr/scripts/routes-sync.sh fw >/dev/null 2>&1 || true
fi
exit 0
