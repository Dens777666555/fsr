#!/bin/sh
# Loaded only for OpenWrt LAN DNS changes. Never import or restore the whole
# dhcp package: it also contains leases, static hosts and other instances.
dnsmasq_uci() {
  if [ -n "${dm_dir:-}" ]; then uci -q -c "$dm_dir" "$@"; else uci -q "$@"; fi
}

dnsmasq_read() {
  # Preserve list order, option vs list and missing keys. UCI text is data,
  # never a shell script. Refuse values that cannot round-trip unambiguously.
  { dnsmasq_uci -N export "${dm_package:-dhcp}" && echo FSR_END; } | awk '
    $1=="config" {
      first=($2=="dnsmasq" && !seen)
      if (first) {
        seen=1; name=$3
        if (name!="" && name!~/^\047[a-zA-Z0-9_]+\047$/) bad=1
      }
      next
    }
    first && ($2=="server" || $2=="noresolv") {
      if (NF!=3 || $3!~/^\047[^\047\\[:cntrl:]]+\047$/ ||
          ($1!="option" && ($1!="list" || $2!="server"))) bad=1
      row=$1 " " $2 " " substr($3,2,length($3)-2)
      if ($2=="noresolv") nr="\n" row
      else servers=servers "\n" row
    }
    END {
      if (!seen || bad || $0!="FSR_END") exit 1
      print "dnsmasq " (name!=""?name:"@0") nr servers
    }'
}

dnsmasq_reload() {
  /etc/init.d/dnsmasq reload
}

dnsmasq_no_pending() {
  _delta="$(dnsmasq_uci changes "$dm_package")" && [ -z "$_delta" ]
}

# Stage in a private delta directory. Never commit/revert LuCI's edits.
dnsmasq_write() (
  before="$1"; after="$2"
  work="$(mktemp -d "$FSR_RUN/dhcp.XXXXXX")" || exit 1
  trap 'rm -rf "$work"' 0
  key="$dm_package.@dnsmasq[0]"
  for opt in server noresolv; do
    case "$before" in
      *" $opt "*) dnsmasq_uci -t "$work" delete "$key.$opt" || exit 1 ;;
    esac
  done
  while read -r kind opt value; do
    case "$kind:$opt" in
      dnsmasq:*) continue ;;
      option:server|option:noresolv) op=set ;;
      list:server) op=add_list ;;
      *) exit 1 ;;
    esac
    dnsmasq_uci -t "$work" "$op" "$key.$opt=$value" || exit 1
  done <<EOF
$after
EOF
  dnsmasq_no_pending && [ "$(dnsmasq_read)" = "$before" ] &&
    dnsmasq_uci -t "$work" commit "$dm_package" && [ "$(dnsmasq_read)" = "$after" ]
)

dnsmasq_sync() (
  backup="$FSR_ETC/dnsmasq.before-lan"
  [ "$FSR_PLATFORM" = openwrt ] || exit 0
  [ ! -L "$backup" ] || exit 1
  if [ "$1" = down ] && [ ! -e "$backup" ]; then exit 0; fi
  umask 077
  dm_package=dhcp
  dm_dir=""
  if ! dnsmasq_no_pending; then
    # UCI reads public deltas even with -t. Do not enable over pending
    # operator edits. For emergency recovery use a private package name so
    # neither committing nor reverting the user's pending changes is needed.
    [ "$1" = down ] || exit 1
    cfg=/etc/config/dhcp
    [ -f "$cfg" ] && [ ! -L "$cfg" ] && [ ! -e /var/run/uci/dhcp ] || exit 1
    dm_dir="$(mktemp -d "${cfg%/*}/.fsr.XXXXXX")" || exit 1
    trap 'rm -rf "$dm_dir"' 0
    dm_package="fsrdns${dm_dir##*.}"
    sig="$(sha256sum "$cfg")" && cp -p "$cfg" "$dm_dir/$dm_package" || exit 1
  fi
  now="$(dnsmasq_read)" || exit 1
  section="$(printf '%s\n' "$now" | head -n 1)"
  if [ -e "$backup" ]; then
    [ -f "$backup" ] && read -r port < "$backup" && fsr_valid_port "$port" || exit 1
    before="$(sed '1d' "$backup")" || exit 1
    [ "$(printf '%s\n' "$before" | head -n 1)" = "$section" ] || exit 1
  else
    port="$SD_PORT"
    before="$now"
  fi
  target="127.0.0.1#$port"
  ours="$section
option noresolv 1
list server $target"
  if [ "$1" = up ]; then
    if [ -e "$backup" ]; then
      [ "$port" = "$SD_PORT" ] && [ "$now" = "$ours" ]
      exit $?
    fi
    # Respect a separately configured upstream and non-standard dnsmasq.
    case "$(uci -q get 'dhcp.@dnsmasq[0].port' 2>/dev/null)" in ''|53) ;; *) exit 1 ;; esac
    case "$now" in *" server $target"*) exit 1 ;; esac
    tmp="$(mktemp "$FSR_ETC/.dnsmasq.XXXXXX")" || exit 1
    trap 'rm -f "$tmp"' 0
    printf '%s\n%s\n' "$port" "$before" > "$tmp" && chmod 600 "$tmp" &&
      mv -f "$tmp" "$backup" || exit 1
    dnsmasq_write "$now" "$ours" && dnsmasq_reload
    exit $?
  fi

  # An administrator may have changed either field while FSR was active.
  # Only undo values we still own. Keep newly appended servers in order.
  if [ "$now" != "$ours" ] && [ "$now" != "$before" ]; then
    before="$(printf '%s\n' "$before" FSR_CURRENT "$now" | awk -v mine="$target" '
      /^FSR_CURRENT$/ { current=1; next }
      !current && /^dnsmasq / { section=$0 }
      $2=="noresolv" { nr[current+0]="\n" $0 }
      $2=="server" {
        if (current && $3==mine) found=1
        else server[current+0]=server[current+0] "\n" $0
      }
      END {
        print section (nr[1]=="\noption noresolv 1" ? nr[0] : nr[1]) \
              (found ? server[0] : "") server[1]
      }')" || exit 1
  fi
  if [ "$now" != "$before" ]; then
    dnsmasq_write "$now" "$before" || exit 1
    if [ -n "$dm_dir" ]; then
      # Publish only if the committed file has not changed in the meantime.
      [ ! -L "$cfg" ] && [ "$sig" = "$(sha256sum "$cfg")" ] &&
        mv -f "$dm_dir/$dm_package" "$cfg" || exit 1
    fi
  fi
  # Also reload on a retry after a successful commit but a failed reload.
  dnsmasq_reload && rm -f "$backup"
)
