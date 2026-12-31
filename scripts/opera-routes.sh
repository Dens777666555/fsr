#!/bin/sh
# Sourced by the Opera manager, status reader and routes-sync. No commands
# at file scope. The manager and route writer hold the common FSR lock.

# Only canonical, globally routable IPv4 literals may enter a policy from
# proxy diagnostics or DNS. In particular never accept CIDRs, LAN or TUN IPs.
fsr_public_v4() {
  LC_ALL=C awk -F. '
    NF==4 && /^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$/ {
      for (i=1;i<=4;i++) if ($i>255 || $i~/^0[0-9]/) next
      if ($1==0 || $1==10 || $1==127 || $1>=224 ||
          ($1==100 && $2>=64 && $2<=127) || ($1==169 && $2==254) ||
          ($1==172 && $2>=16 && $2<=31) ||
          ($1==192 && ($2==168 || ($2==0 && ($3==0 || $3==2)) || ($2==88 && $3==99))) ||
          ($1==198 && ($2==18 || $2==19 || ($2==51 && $3==100))) ||
          ($1==203 && $2==0 && $3==113)) next
      if (!seen[$0]++) print
    }'
}

fsr_opera_endpoint() (
  case "$1" in
    'Selected endpoint address: '*|'MAIN '*': '*'Selected endpoint address: '*)
      addr="${1#*Selected endpoint address: }" ;;
    *) exit 1 ;;
  esac
  port="${addr##*:}"
  case "$port" in ''|0*|*[!0-9]*) exit 1 ;; esac
  [ "${#port}" -le 5 ] && [ "$port" -le 65535 ] && [ "$addr" != "$port" ] || exit 1
  ip="${addr%:*}"
  case "$ip" in ''|*[!0-9.]*) exit 1 ;; esac
  [ "$(printf '%s\n' "$ip" | fsr_public_v4)" = "$ip" ] && ! fsr_warp_ip "$ip" &&
    [ "$ip" != "${USQUE_ENDPOINT:-}" ] || exit 1
  printf '%s\n' "$ip"
)

# Interface UP alone is insufficient. Fail-Open can be armed with the TUN
# still present, and a recreated TUN can have a different source address.
fsr_opera_warp_src() (
  [ ! -f "$FSR_RUN/usque-failopen" ] || [ "${FSR_WARP_RECOVER:-0}" = 1 ] || exit 1
  [ "$USQUE_IFACE" != opera0 ] && fsr_valid_ifname "$USQUE_IFACE" &&
    fsr_warp_link_up "$USQUE_IFACE" || exit 1
  src="$(ip -4 addr show dev "$USQUE_IFACE" 2>/dev/null | awk '$1=="inet" {split($2,a,"/");print a[1];exit}')"
  case "$src" in ''|0.*|127.*|172.16.0.3|*[!0-9.]*) exit 1 ;; esac
  fsr_valid_ipv4_or_cidr "$src" && printf '%s\n' "$src"
)

# This table has NO default and is consulted only for router-originated
# traffic (iif lo). Neither forwarded LAN traffic nor the proxy's outgoing
# connections can be caught in an opera0 -> opera0 loop.
fsr_opera_destinations() (
  printf '%s\n' 77.111.244.0/22 185.26.182.0/24
  file="$FSR_RUN/opera-endpoint"
  [ -f "$file" ] && [ ! -L "$file" ] || exit 0
  IFS= read -r host < "$file" || exit 1
  fsr_opera_endpoint "Selected endpoint address: $host:443"
)

fsr_service_rule_live() {
  printf '%s\n' "$2" | awk -v t="$1" -v dst="$3" '
    $1=="1485:" && $2=="from" && $3=="all" && $4=="to" &&
    $6=="iif" && $7=="lo" && $8=="lookup" && $9==t && NF==9 {
      sub(/\/32$/, "", $5)
      if ($5==dst) found=1
    } END {exit !found}'
}

# Match the entire route, including preferred source and our private metric.
# A same-prefix replacement with a different owner must survive cleanup.
fsr_service_route_live() {
  printf '%s\n' "$1" | awk -v dst="$2" -v dev="$3" -v src="$4" '
    {sub(/\/32$/,"",$1)}
    $1==dst && $2=="dev" && $3==dev {
      source=metric=0
      for(i=4;i<NF;i++) {
        if ($i=="src" && $(i+1)==src) source=1
        if ($i=="metric" && $(i+1)==19901) metric=1
      }
      if (source && metric) found=1
    }
    END {exit !found}'
}

fsr_opera_service_ready() (
  ledger="$FSR_RUN/opera-warp.applied"
  [ -s "$ledger" ] && [ ! -L "$ledger" ] && [ -n "$1" ] || exit 1
  read -r _ _ _ table < "$ledger" || exit 1
  case "$table" in 19[0-9]) ;; *) exit 1 ;; esac
  if [ "$#" -gt 1 ]; then targets="$2"; else targets="$(fsr_opera_destinations)" || exit 1; fi
  expected="$(for dest in $targets; do
    printf '%s %s %s %s\nrule %s 1485 %s\n' "$dest" "$USQUE_IFACE" "$1" "$table" "$dest" "$table"
  done)"
  [ "$(cat "$ledger")" = "$expected" ] || exit 1
  rules="$(ip rule show 2>/dev/null)" && routes="$(fsr_table_routes "$table")" || exit 1
  for dest in $targets; do
    fsr_service_rule_live "$table" "$rules" "$dest" &&
      fsr_service_route_live "$routes" "$dest" "$USQUE_IFACE" "$1" || exit 1
  done
)

fsr_opera_service_clear() (
  ledger="$FSR_RUN/opera-warp.applied"
  [ ! -L "$ledger" ] || exit 1
  [ -e "$ledger" ] || exit 0
  [ -f "$ledger" ] && [ -r "$ledger" ] || exit 1
  while read -r dest dev src table; do
    case "$table" in 19[0-9]) ;; *) exit 1 ;; esac
    target="$dest"
    if [ "$dest" = rule ]; then target="$dev"; fi
    case "$target" in
      77.111.244.0/22|185.26.182.0/24) ;;
      *) [ -n "$target" ] && [ "$(printf '%s\n' "$target" | fsr_public_v4)" = "$target" ] || exit 1 ;;
    esac
    if [ "$dest" = rule ]; then
      [ "$src" = 1485 ] || exit 1
      rules="$(ip rule show 2>/dev/null)" || exit 1
      if fsr_service_rule_live "$table" "$rules" "$target"; then
        ip rule del to "$target" iif lo lookup "$table" priority 1485 || exit 1
      fi
      continue
    fi
    fsr_valid_ifname "$dev" && [ "$dev" != opera0 ] && fsr_valid_ipv4_or_cidr "$src" || exit 1
    routes="$(fsr_table_routes "$table")" || exit 1
    if fsr_service_route_live "$routes" "$dest" "$dev" "$src"; then
      ip route del "$dest" dev "$dev" src "$src" table "$table" metric 19901 || exit 1
    fi
  done < "$ledger"
  rm -f "$ledger"
)

# Bring up the service path before starting Opera, then include the exact
# selected host once the private log reader has observed it. Never replace.
fsr_opera_service_sync() (
  umask 077
  ledger="$FSR_RUN/opera-warp.applied"
  if [ "$OPERA_VIA_WARP" != 1 ] || ! src="$(fsr_opera_warp_src)"; then
    fsr_opera_service_clear
    exit $?
  fi
  targets="$(fsr_opera_destinations)" || exit 1
  fsr_opera_service_ready "$src" "$targets" && exit 0
  set -- $targets
  if [ "$#" = 3 ] && fsr_opera_service_ready "$src" "$1 $2"; then
    # Discovery just completed. Keep the two working bootstrap routes live.
    read -r _ _ _ table < "$ledger" || exit 1
    targets="$3"
  else
    fsr_opera_service_clear || exit 1
    table="$(fsr_choose_route_table "$ROUTE_TABLE")" || exit 1
    (set -C; : > "$ledger") || exit 1
  fi
  trap 'fsr_opera_service_clear || fsr_log "Opera: incomplete service route cleanup"' 0
  trap 'exit 1' HUP INT TERM
  for dest in $targets; do
    ip route add "$dest" dev "$USQUE_IFACE" src "$src" table "$table" metric 19901 || exit 1
    printf '%s %s %s %s\n' "$dest" "$USQUE_IFACE" "$src" "$table" >> "$ledger" || {
      ip route del "$dest" dev "$USQUE_IFACE" src "$src" table "$table" metric 19901
      exit 1
    }
    # Scope each lookup to its own destination as well as the local origin.
    # Even a peer adding a default to this table cannot capture other traffic.
    ip rule add to "$dest" iif lo lookup "$table" priority 1485 || exit 1
    printf 'rule %s 1485 %s\n' "$dest" "$table" >> "$ledger" || {
      ip rule del to "$dest" iif lo lookup "$table" priority 1485
      exit 1
    }
  done
  trap - 0 HUP INT TERM
)

# The primary default stays first in routes.applied for older readers.
fsr_opera_split() {
  [ -s "$FSR_RUN/routes.applied" ] && [ ! -L "$FSR_RUN/routes.applied" ] &&
    awk -v m="$FSR_ROUTE_METRIC" 'NR>1 && $1=="default" && $2=="opera0" && $3==m && $4~/^19[0-9]$/ {ok=1} END {exit !ok}' "$FSR_RUN/routes.applied"
}

# Domain resolutions are short-lived, private and independent of presets such
# as custom.list. Refuse addresses of the tunnels and of the proxy itself.
fsr_geo_lookup() (
  host="$1"
  # Some resolvers print partial records before exiting with an error.
  reply="$(fsr_dns_run nslookup "$host" "${EXTERNAL_DNS_IP:-127.0.0.1}" 2>/dev/null)" || exit 0
  printf '%s\n' "$reply" |
    awk '/^Name:/ {answer=1; next} answer && /Address/ {for(i=1;i<=NF;i++) print $i}' |
    fsr_public_v4 | awk -v host="$host" 'NR<=8 {print host, $1}'
)

# Resolve up to four names at a time. Reuse answers for one minute, but
# always look up newly requested names. Never block status polling on DNS.
fsr_geo_refresh() (
  set -f
  umask 077
  if [ "${FSR_GEO_PENDING:-0}" = 1 ]; then
    hosts="$(fsr_geo_domains "$FSR_RUN/opera.lock/geo_exit.list")" || exit 1
  else
    hosts="$(fsr_geo_domains)" || exit 1
  fi
  map="$FSR_RUN/geo-resolved"
  [ ! -L "$map" ] && { [ ! -e "$map" ] || [ -f "$map" ]; } || exit 1
  if [ -z "$hosts" ]; then rm -f "$map"; exit $?; fi
  now="$(date +%s)" || exit 1
  srv="${EXTERNAL_DNS_IP:-127.0.0.1}"
  dir="$(mktemp -d "$FSR_RUN/geo.XXXXXX")" || exit 1
  trap 'rm -rf "$dir"' 0
  trap 'exit 1' HUP INT TERM
  # Keep the original expiry when adding entries to a fresh cache.
  cached=0
  if [ -s "$map" ]; then
    read -r stamp dns < "$map" || exit 1
    case "$stamp" in ''|*[!0-9]*) ;; *)
      if [ "$srv" = "$dns" ] && [ "$now" -ge "$stamp" ] && [ $((now-stamp)) -lt "$FSR_GEO_TTL" ]; then cached="$stamp"; fi ;;
    esac
  fi
  count=0; pending=0
  for host in $hosts; do
    count=$((count+1))
    if [ "$cached" != 0 ] && awk -v h="$host" '$1==h {print; hit=1} END {exit !hit}' "$map" > "$dir/$count"; then continue; fi
    fsr_geo_lookup "$host" > "$dir/$count" &
    pending=$((pending+1))
    if [ "$pending" = 4 ]; then wait; pending=0; fi
  done
  wait
  reuse="$cached"
  [ "$cached" != 0 ] || cached="$now"
  printf '%s %s\n' "$cached" "$srv" > "$dir/map" || exit 1
  set +f
  # The TTL schedules a retry, not removal. Only an active name with no
  # fresh public A records may keep its own last answer. A successful
  # answer replaces the entire old set, including after a partial outage.
  cat "$dir"/[0-9]* > "$dir/answers" || exit 1
  previous=/dev/null
  if [ -s "$map" ]; then previous="$map"; fi
  # Keep per-host success times and reuse state in this same atomic map.
  # Address rows remain exactly "host IPv4". Old two-column caches use
  # their original header time until the next successful lookup.
  awk -v names="$hosts" -v now="$now" -v reuse="$reuse" '
    BEGIN {n=split(names,h); for (i=1;i<=n;i++) active[h[i]]=1}
    FILENAME==ARGV[1] {answer[$1]=1; print; next}
    FNR==1 {previous=$1; next}
    $1=="#dns" && $3~/^[0-9]+$/ {time[$2]=$3; stale[$2]=($4==1); next}
    NF==2 && ($1 in active) {
      prior[$1]=1
      if (!($1 in answer) && ++kept[$1]<=8) print $1,$2
    }
    END {
      for (name in active) {
        if (!(name in answer) && !(name in prior)) continue
        cached=(name in prior) && (reuse || !(name in answer))
        ts=cached ? (name in time ? time[name] : previous) : now
        if (ts~/^[0-9]+$/) print "#dns",name,ts,(!(name in answer) || (cached && stale[name]))+0
      }
    }
  ' "$dir/answers" "$previous" >> "$dir/map" || exit 1
  mv -f "$dir/map" "$map"
)

# Report only the oldest retained answer that still has live Opera rules.
# Never expose the names or addresses to the polling endpoint.
fsr_geo_last_good() (
  file="$FSR_RUN/geo-resolved"
  [ -n "$1" ] && [ -f "$file" ] && [ ! -L "$file" ] || exit 0
  awk -v routed="$1" '
    BEGIN {n=split(routed,h); for (i=1;i<=n;i++) live[h[i]]=1}
    $1=="#dns" && ($2 in live) && $4==1 && $3~/^[1-9][0-9]*$/ && length($3)<=10 {
      if (!min || $3+0<min) min=$3+0
    }
    END {if (min) printf "%.0f",min}
  ' "$file"
)

fsr_geo_addresses() (
  file="$FSR_RUN/geo-resolved"
  [ -f "$file" ] && [ ! -L "$file" ] || exit 0
  node=""
  if [ -f "$FSR_RUN/opera-endpoint" ] && [ ! -L "$FSR_RUN/opera-endpoint" ]; then
    read -r node < "$FSR_RUN/opera-endpoint" || exit 1
  fi
  awk -v node="$node" -v peer="$USQUE_ENDPOINT" '
    NR>1 && NF==2 && $2!=node && $2!=peer {print $2}
  ' "$file" | fsr_public_v4 | while IFS= read -r addr; do
    if ! fsr_warp_ip "$addr"; then printf '%s\n' "$addr"; fi
  done
)

# QUIC (UDP 443) bypasses the TCP-only Opera proxy. Only when opera0 is
# up in geo mode may LAN clients be forced onto TCP for the currently
# resolved geo addresses; routes-sync installs a reversible drop for
# exactly these addresses and removes it when Opera stops.
fsr_quic_block_addresses() (
  [ -s "$FSR_RUN/geo-resolved" ] && [ ! -L "$FSR_RUN/geo-resolved" ] || exit 0
  fsr_geo_addresses
)

# Check the live default, bound-probe rule and *owned* LAN lookups. Map
# results back to names, never exposing resolved addresses in the status.
fsr_geo_live() (
  ledger="$FSR_RUN/routes.applied"
  [ -s "$ledger" ] && [ ! -L "$ledger" ] || exit 1
  table="$(awk -v m="$FSR_ROUTE_METRIC" '$1=="default" && $2=="opera0" && $3==m {print $4; exit}' "$ledger")"
  case "$table" in 19[0-9]) ;; *) exit 1 ;; esac
  routes="$(fsr_table_routes "$table")" || exit 1
  printf '%s\n' "$routes" | awk -v m="$FSR_ROUTE_METRIC" '
    $1=="default" && $2=="dev" && $3=="opera0" {
      for(i=4;i<NF;i++) if ($i=="metric" && $(i+1)==m) live=1
    } END {exit !live}' || exit 1
  rules="$(ip rule show 2>/dev/null)" || exit 1
  map="$FSR_RUN/geo-resolved"
  if [ ! -s "$map" ] || [ -L "$map" ]; then map=/dev/null; fi
  printf '%s\n' "$rules" | awk -v tab="$table" '
    FILENAME==ARGV[1] {
      if ($4==tab && $1==1489 && $2=="opera0") bound=1
      if ($4==tab && $1==1495) {sub(/\/32$/, "", $2); owned[$2,$3]=1}
      next
    }
    FILENAME==ARGV[2] {if (FNR>1 && NF==2) {n++; host[n]=$1; addr[n]=$2} next}
    NF==7 && $2=="from" && $6=="lookup" && $7==tab {
      if ($1=="1489:" && $3=="all" && $4=="oif" && $5=="opera0") probe=1
      sub(/\/32$/, "", $3); sub(/\/32$/, "", $5)
      if ($1=="1495:" && $4=="to" && ($3,$5) in owned) routed[$5]=1
    }
    END {
      if (!bound || !probe) exit 1
      for (i=1; i<=n; i++) {
        names[host[i]]=1
        if (!(addr[i] in routed)) incomplete[host[i]]=1
      }
      for (name in names) if (!(name in incomplete)) print name
    }' "$ledger" "$map" -
)

# Stage names under the operation lock. The real preset is published only
# after the HEV pair, service egress and every requested host are verified.
fsr_geo_stage() (
  umask 077
  old="$FSR_PRESETS/geo_exit.list"
  next="$FSR_RUN/opera.lock/geo_exit.list"
  [ -d "$FSR_PRESETS" ] && [ ! -L "$FSR_PRESETS" ] && [ ! -L "$old" ] || exit 7
  if [ -e "$old" ]; then
    [ -f "$old" ] && cp "$old" "$FSR_RUN/opera.lock/previous" && cp "$old" "$next" || exit 7
  else
    : > "$next" || exit 7
  fi
  saved="$(fsr_geo_domains "$next")" || exit 2
  added=0
  while IFS= read -r name; do
    fsr_valid_sni "$name" || exit 2
    if ! printf '%s\n' "$saved" | grep -Fxq "$name"; then
      if [ "$added" = 0 ] && [ -s "$next" ]; then printf '\n' >> "$next" || exit 7; fi
      echo "$name" >> "$next" || exit 7
      added=1
      saved="$saved
$name"
    fi
  done <<EOF
$1
EOF
  fsr_geo_domains "$next" >/dev/null || exit 2
)
