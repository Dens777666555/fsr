#!/bin/sh
# Bounded, fixed-pool transport checks. These identify candidates only.
# A successful check through usque0 is still required for route recovery.

# QUIC version negotiation (RFC 9000 sections 6 and 17.2.1). A UDP send
# alone cannot prove reachability. Require echoed connection IDs and v1.
fsr_probe_vn_reply() {
  (
    if command -v hexdump >/dev/null 2>&1; then
      head -c 512 "$1" 2>/dev/null | hexdump -v -e '1/1 "%u "'
    else
      od -An -v -tu1 -N 512 "$1" 2>/dev/null
    fi
  ) | awk -v dcid="$2" -v scid="$3" '
    { for (i=1; i<=NF; i++) b[++n]=$i }
    END {
      if (n<27 || (n-23)%4 || b[1]<128 || b[2]+b[3]+b[4]+b[5] || b[6]!=8 || b[15]!=8) exit 1
      for (i=1; i<=8; i++) {
        if (sprintf("%c",b[i+6])!=substr(scid,i,1) || sprintf("%c",b[i+15])!=substr(dcid,i,1)) exit 1
      }
      for (i=24; i<=n; i+=4) if (b[i]+b[i+1]+b[i+2]==0 && b[i+3]==1) found=1
      exit !found
    }'
}

fsr_probe_udp() {
  _start="$(awk '{print $1}' /proc/uptime 2>/dev/null)" || return 1
  # Record the first datagram, not nc's subsequent idle timeout.
  (
    if [ "$_udp_tool" = socat ]; then
      if command -v timeout >/dev/null 2>&1; then
        timeout 2 socat -T 1 - "UDP4:$1:$2" < "$_work/request" 2>/dev/null
      else
        socat -T 1 - "UDP4:$1:$2" < "$_work/request" 2>/dev/null
      fi
    elif command -v timeout >/dev/null 2>&1; then
      timeout 2 nc -u -w 1 "$1" "$2" < "$_work/request" 2>/dev/null
    else
      nc -u -w 1 "$1" "$2" < "$_work/request" 2>/dev/null &
      _ncp=$!
      (sleep 2; kill "$_ncp" 2>/dev/null || true) &
      _tkp=$!
      wait "$_ncp" 2>/dev/null || true
      kill "$_tkp" 2>/dev/null || true
    fi
  ) | (
    dd bs=512 count=1 of="$_work/$3.reply" 2>/dev/null || exit 1
    _finish="$(awk '{print $1}' /proc/uptime 2>/dev/null)" || exit 1
    fsr_probe_vn_reply "$_work/$3.reply" "$_dcid" "$_scid" || exit 1
    awk -v start="$_start" -v finish="$_finish" 'BEGIN {ms=int((finish-start)*1000); print (ms>0 ? ms : 1)}'
  )
}

fsr_probe_tls() {
  _proto="$1"; _addr="$2"; _port="$3"
  if [ "$_proto" = h3 ]; then set -- --http3-only; else set -- --http2; fi
  # WARP uses a registered endpoint public key instead of a Web PKI name.
  # Only this empty transport probe can use that pin. No credentials, proxy,
  # redirects or response body. Never disable CA validation without the pin.
  if [ -s "$_work/pub.pem" ]; then
    set -- "$@" --pinnedpubkey "$_work/pub.pem" --insecure
  fi
  _timing="$(curl -q -s --noproxy '*' --proto '=https' --proto-redir '=https' \
    --resolve "$_sni:$_port:$_addr" --connect-timeout 1 --max-time 2 --max-filesize 4096 \
    "$@" -o /dev/null -w '%{http_version} %{time_appconnect}' "https://$_sni:$_port/" 2>/dev/null)" || return 1
  printf '%s\n' "$_timing" | awk -v want="$_proto" '
    NF==2 && ("h" int($1))==want && $2 ~ /^[0-9]+\.[0-9]+$/ && $2>0 {
      ms=int($2*1000+0.5); print (ms>0 ? ms : 1); found=1
    }
    END {exit !found}'
}

fsr_probe_one() {
  _h3=0; _h2=0
  if [ "$_curl3" = true ]; then
    _h3="$(fsr_probe_tls h3 "$1" "$2")" || _h3=0
  elif [ "$_udp" = true ]; then
    _h3="$(fsr_probe_udp "$1" "$2" "$3")" || _h3=0
  fi
  # Cloudflare only documents TCP fallback on port 443.
  if [ "$2" = 443 ] && [ "$_curl2" = true ]; then
    _h2="$(fsr_probe_tls h2 "$1" "$2")" || _h2=0
  fi
  printf '%s\t%s\t%s\t%s\n' "$1" "$2" "$_h3" "$_h2" > "$_work/$3.row"
}

fsr_probe_run() (
  umask 077
  set +f
  fsr_usque_managed && fsr_ensure_run_dir || exit 1
  _work="$(mktemp -d "$FSR_RUN/warp-probe.XXXXXX")" || exit 1
  trap 'rm -rf "$_work"' 0
  trap 'exit 1' INT TERM HUP
  fsr_warp_sni || exit 1
  _sni="${WARP_SNI:-$FSR_WARP_DEFAULT_SNI}"
  _curl3=false; _curl2=false; _udp=false
  _features="$(curl -q --version 2>/dev/null)" || _features=""
  case "$_features" in *HTTP3*) _curl3=true ;; esac
  case "$_features" in *HTTP2*) _curl2=true ;; esac
  if ! jq -er '.endpoint_pub_key | select(type=="string" and startswith("-----BEGIN PUBLIC KEY-----"))' \
    "$FSR_USQUE_DIR/config.json" > "$_work/pub.pem" 2>/dev/null; then
    rm -f "$_work/pub.pem"
  fi
  _udp_tool=""
  if [ "$_curl3" = false ] && (command -v hexdump >/dev/null 2>&1 || command -v od >/dev/null 2>&1); then
    _udp_tool="$(fsr_probe_udp_tool)" || _udp_tool=""
  fi
  if [ -n "$_udp_tool" ]; then
    _ids="$(head -c 16 /dev/urandom 2>/dev/null | sha256sum 2>/dev/null | awk '{print substr($1,1,16)}')"
    if [ "${#_ids}" != 16 ] && command -v hexdump >/dev/null 2>&1; then
      _ids="$(hexdump -n 8 -v -e '1/1 "%02x"' /dev/urandom 2>/dev/null | tr -d ' \n')"
    fi
    [ "${#_ids}" = 16 ] || _ids="$(od -An -tx1 -N 8 /dev/urandom 2>/dev/null | tr -d ' \n')"
    if [ "${#_ids}" = 16 ]; then
      _dcid="${_ids%????????}"; _scid="${_ids#????????}"
      # 1200 byte long header with the reserved version 0x0a0a0a0a.
      printf '\300\012\012\012\012\010%s\010%s' "$_dcid" "$_scid" > "$_work/request" &&
        dd if=/dev/zero bs=1177 count=1 2>/dev/null >> "$_work/request" && _udp=true
    fi
  fi
  _count=0; _pids=""
  for _ip in 162.159.198.2 162.159.198.1 162.159.197.2 162.159.197.1 162.159.195.1 162.159.193.1 162.159.192.1 \
    162.159.199.1 162.159.199.2; do
    for _p in 443 8443 4443 500 1701 4500; do
      _count=$((_count + 1))
      fsr_probe_one "$_ip" "$_p" "$_count" &
      _pids="$_pids $!"
      # Stay within the panel timeout while bounding RAM on small routers.
      if [ $((_count % 4)) = 0 ]; then
        for _job in $_pids; do wait "$_job" || exit 1; done
        _pids=""
      fi
    done
  done
  for _job in $_pids; do wait "$_job" || exit 1; done
  [ "$_udp" = false ] || _curl3=true
  jq -Rcs --arg sni "$_sni" --arg mode "$USQUE_TRANSPORT" --argjson ts "$(date +%s)" \
    --argjson h3 "$_curl3" --argjson h2 "$_curl2" '
    split("\n") | map(select(length>0) | split("\t") |
      {endpoint:.[0],port:(.[1]|tonumber),h3_ms:(.[2]|tonumber),h2_ms:(.[3]|tonumber)}) |
    if length!=54 then error("incomplete probe") else . end |
    . as $nodes |
    [ .[] | . as $node | ("h3","h2") as $proto |
      select($mode=="auto" or $mode==$proto) |
      $node[$proto+"_ms"] as $ms | select($ms>0) |
      {endpoint:$node.endpoint, port:$node.port, transport:$proto, latency_ms:$ms}
    ] | min_by(.latency_ms) as $best |
    {ok:true,ts:$ts,sni:$sni,capabilities:{h3:$h3,h2:$h2},nodes:$nodes,best:$best}
  ' "$_work"/*.row > "$_work/result" || exit 1
  cat "$_work/result"
)

fsr_probe_pick() {
  _pick="$(jq -er '.best | select(.!=null) | [.endpoint,.port,.transport] | @tsv' "$1" 2>/dev/null)" || return 1
  read -r PICK_IP PICK_PORT PICK_MODE <<EOF
$_pick
EOF
  fsr_warp_pair "$PICK_IP" "$PICK_PORT" || return 1
  case "$PICK_MODE" in h2|h3) ;; *) return 1 ;; esac
  [ "$USQUE_TRANSPORT" = auto ] || [ "$USQUE_TRANSPORT" = "$PICK_MODE" ]
}

# Manual application commits the two settings together. Watchdog picks are
# ephemeral and never overwrite the user's persisted settings.
fsr_warp_save_pick() (
  umask 077
  fsr_usque_managed && fsr_warp_pair "$PICK_IP" "$PICK_PORT" &&
    [ -f "$FSR_CONF" ] && [ ! -L "$FSR_CONF" ] || exit 1
  tmp="$(mktemp "$FSR_CONF.XXXXXX")" || exit 1
  trap 'rm -f "$tmp"' 0
  awk -v ip="$PICK_IP" -v port="$PICK_PORT" '
    !/^[[:space:]]*(USQUE_ENDPOINT|USQUE_PORT)[[:space:]]*=/ {print}
    END { print "USQUE_ENDPOINT=\"" ip "\""; print "USQUE_PORT=\"" port "\"" }
  ' "$FSR_CONF" > "$tmp" && chmod 600 "$tmp" && mv -f "$tmp" "$FSR_CONF" &&
    rm -f "$FSR_RUN/usque-candidate" "$FSR_RUN/warp-probe.json" &&
    fsr_warp_state usque-mode "$PICK_MODE"
)

# Keep only the last complete interactive result, usable for five minutes.
fsr_probe_cache() (
  umask 077
  tmp="$(mktemp "$FSR_RUN/warp-result.XXXXXX")" || exit 1
  trap 'rm -f "$tmp"' 0
  rm -f "$FSR_RUN/warp-probe.json" &&
    fsr_probe_run > "$tmp" && mv -f "$tmp" "$FSR_RUN/warp-probe.json"
)

fsr_probe_requested() {
  _cache="$FSR_RUN/warp-probe.json"
  [ -f "$_cache" ] && [ ! -L "$_cache" ] || return 1
  fsr_warp_sni || return 1
  _ts="$(jq -er --arg sni "${WARP_SNI:-$FSR_WARP_DEFAULT_SNI}" \
    'select(.ok==true and .sni==$sni) | .ts | select(type=="number")' "$_cache" 2>/dev/null)" || return 1
  case "$_ts" in ''|*[!0-9]*) return 1 ;; esac
  _now="$(date +%s)" || return 1
  [ "$_now" -ge "$_ts" ] && [ $((_now - _ts)) -le 300 ] || return 1
  _pick="$(jq -sr '
    select(length==1) | .[0] |
    select(type=="object" and (.endpoint|type)=="string" and (.port|type)=="number" and .port==(.port|floor) and (.transport|type)=="string") |
    "\(.endpoint) \(.port) \(.transport)"
  ' 2>/dev/null)" || return 1
  [ -n "$_pick" ] || return 1
  read -r PICK_IP PICK_PORT PICK_MODE <<EOF
$_pick
EOF
  fsr_warp_pair "$PICK_IP" "$PICK_PORT" || return 1
  case "$PICK_MODE" in h2|h3) ;; *) return 1 ;; esac
  [ "$USQUE_TRANSPORT" = auto ] || [ "$USQUE_TRANSPORT" = "$PICK_MODE" ] || return 1
  jq -e --arg ip "$PICK_IP" --argjson port "$PICK_PORT" --arg mode "$PICK_MODE" '
    any((.nodes // [])[];
      .endpoint==$ip and .port==$port and
      (($mode=="h3" and ((.h3_ms // 0) | type=="number") and (.h3_ms // 0) > 0) or
       ($mode=="h2" and ((.h2_ms // 0) | type=="number") and (.h2_ms // 0) > 0)))
  ' "$_cache" >/dev/null 2>&1
}

# Legacy preview endpoint. This action never creates a host interface.
# Accept only its single success record. Never return or log donor or stderr.
fsr_warp_test() (
  _migrate=false
  _donor="$1"
  set -- "$FSR_SBIN/warp-cli" -config "$FSR_USQUE_DIR/config.json"
  if [ -n "$_donor" ]; then
    fsr_valid_donor "$_donor" || exit 1
    _migrate=true
    umask 077
    unset WARP_DONOR_ADDR WARP_DONOR_USER WARP_DONOR_PASS
    WARP_DONOR_ENV_FILE="$(mktemp "$FSR_RUN/preview.XXXXXX")" || exit 1
    trap 'rm -f "$WARP_DONOR_ENV_FILE"' 0
    trap 'exit 1' HUP INT TERM
    printf 'WARP_DONOR_ADDR=%s\nWARP_DONOR_USER=\nWARP_DONOR_PASS=\n' "$_donor" > "$WARP_DONOR_ENV_FILE" || exit 1
    export WARP_DONOR_ENV_FILE
    set -- "$@" -timeout 20s -transport h3 -donor env
  else
    set -- "$@" -timeout 8s -transport auto
  fi
  fsr_warp_sni || exit 1
  [ -z "$WARP_SNI" ] || set -- "$@" -sni "$WARP_SNI"
  [ -z "$USQUE_ENDPOINT" ] || set -- "$@" -endpoint "$USQUE_ENDPOINT"
  [ -z "$USQUE_PORT" ] || set -- "$@" -port "$USQUE_PORT"
  if command -v timeout >/dev/null 2>&1; then set -- timeout 24 "$@"; fi
  _out="$("$@" </dev/null 2>/dev/null)" || exit 1
  printf '%s\n' "$_out" | fsr_warp_result "$_migrate"
)

fsr_warp_result() {
  tr -d '\r' | awk -v migrate="$1" '
    NF==5 && $1 ~ /^transport=h[23]$/ && $2=="migrated=" migrate &&
    (migrate=="false" || $1=="transport=h3") && $3 ~ /^loc=[A-Z][A-Z]$/ &&
    $4 ~ /^colo=[A-Z][A-Z][A-Z]$/ && $5 ~ /^warp=(on|plus)$/ {
      transport=substr($1,11); loc=substr($3,5); colo=substr($4,6); warp=substr($5,6)
    }
    END {
      if (NR!=1 || !loc) exit 1
      printf "{\"ok\":true,\"installed\":true,\"transport\":\"%s\",\"migrated\":%s,\"loc\":\"%s\",\"colo\":\"%s\",\"warp\":\"%s\"}\n", transport,migrate,loc,colo,warp
    }'
}

if [ "${0##*/}" = warp-probe.sh ]; then
  SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
  . "${FSR_LIB:-$SCRIPT_DIR/lib.sh}"
  fsr_begin_operation || { echo '{"ok":false,"code":"busy"}'; exit 3; }
  fsr_load_conf
  fsr_usque_managed || { echo '{"ok":false,"code":"unmanaged"}'; exit 4; }
  fsr_probe_run || { echo '{"ok":false,"code":"probe_failed"}'; exit 1; }
fi
