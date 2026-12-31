#!/bin/sh
# Shared by the component commands and api.cgi. No caller-supplied URLs or paths.
# Exit codes: 0 newer, 1 equal/older, 2 malformed. Compare decimal strings without
# converting version components to floating point. Ignore SemVer build metadata.
fsr_update_newer() {
  case "$1$2" in *[!A-Za-z0-9.+-]*) return 2 ;; esac
  LC_ALL=C awk -v lhs="$1" -v rhs="$2" '
    function parse(v, a,   n,i,p,b,c,t) {
      sub(/^v/, "", v)
      if ((p=index(v,"+"))) {
        b=substr(v,p+1); v=substr(v,1,p-1)
        if (b !~ /^[0-9A-Za-z-]+(\.[0-9A-Za-z-]+)*$/) return -1
      }
      n=0
      if ((p=index(v,"-"))) {
        t=substr(v,p+1); v=substr(v,1,p-1)
        if (t !~ /^[0-9A-Za-z-]+(\.[0-9A-Za-z-]+)*$/) return -1
        n=split(t,a,".")
        for(i=1;i<=n;i++) if (a[i] ~ /^0[0-9]+$/) return -1
      }
      if (split(v,c,".")!=3) return -1
      for(i=1;i<=3;i++) {
        if(c[i] !~ /^(0|[1-9][0-9]*)$/) return -1
        a[-i]=c[i]
      }
      return n
    }
    function cmp(x,y,  xn,yn) {
      xn=(x ~ /^[0-9]+$/); yn=(y ~ /^[0-9]+$/)
      if (xn!=yn) return xn ? -1 : 1
      if (xn && length(x)!=length(y)) return length(x)>length(y) ? 1 : -1
      return ("s" x)==("s" y) ? 0 : (("s" x)>("s" y) ? 1 : -1)
    }
    BEGIN {
      m=parse(lhs,a); n=parse(rhs,b)
      if(m<0 || n<0) exit 2
      for(i=1;i<=3;i++) if((d=cmp(a[-i],b[-i]))) exit (d<0)
      if(!m || !n) exit (m>0 || !n)
      for(i=1;i<=m && i<=n;i++) if((d=cmp(a[i],b[i]))) exit (d<0)
      exit (m<=n)
    }'
}

fsr_update_release() {
  case "$1" in
    fsr) UPD_REPO=Dens777666555/fsr ;;
    usque)
      if fsr_usque_softfloat "$(fsr_detect_arch)"; then UPD_REPO=Dens777666555/fsr
      else UPD_REPO=Diniboy1123/usque; fi ;;
    opera) UPD_REPO=Alexey71/opera-proxy ;;
    *) return 2 ;;
  esac
  UPD_RELEASE="$(curl -q -fsSL --proto '=https' --proto-redir '=https' --max-filesize 1048576 -m 5 \
    -H 'User-Agent: FSR-Router' "https://api.github.com/repos/$UPD_REPO/releases/latest" 2>/dev/null)" || return 4
  UPD_TAG="$(printf '%s' "$UPD_RELEASE" | jq -ser '
    select(length==1) | .[0] | select(.draft!=true and .prerelease!=true)
    | .tag_name | select(type=="string" and length>0 and length<128)
    | select((explode | all(.>=33 and .<=126)))' 2>/dev/null)" || return 4
  fsr_update_newer "$UPD_TAG" "0.0.0" || [ "$?" = 1 ] || return 4
  UPD_URL="https://github.com/$UPD_REPO/releases/download/$UPD_TAG"
  if [ "$1" = usque ] && [ "$UPD_REPO" = Dens777666555/fsr ]; then
    UPD_TAG="$FSR_USQUE_SOFTFLOAT_VERSION"
  fi
}

fsr_update_usque_owned() {
  fsr_usque_owned && fsr_usque_managed && [ -f "$FSR_USQUE_BIN" ] &&
    [ -x "$FSR_USQUE_BIN" ] && [ ! -L "$FSR_USQUE_BIN" ]
}

# v5.0.0 uses the "version" subcommand. A SIGILL even on --version is
# decisive: don't hide that status behind a pipe or execute it again.
fsr_update_usque_version() (
  ulimit -c 0 2>/dev/null || :
  _rc=0
  _output="$("$1" --version </dev/null 2>/dev/null)" || _rc=$?
  [ "$_rc" -lt 128 ] || exit "$_rc"
  if [ "$_rc" != 0 ] || [ -z "$_output" ]; then
    _output="$("$1" version </dev/null 2>/dev/null)" || exit "$?"
  fi
  [ -n "$_output" ] || exit 1
  printf '%s\n' "$_output" | awk 'NR==1 {sub(/\r$/, ""); if (!NF) exit 1; print $NF; exit}'
)

# The FSR tag selects the download URL, not the upstream usque version.
# Keep the latter in sync with the source pinned in warp-cli.yml.
FSR_USQUE_SOFTFLOAT_VERSION=v5.0.0
fsr_usque_softfloat() {
  case "$1" in mipsle|mips) return 0 ;; *) return 1 ;; esac
}

# Go emits PT_MIPS_ABIFLAGS in its first ELF page. Check the ABI as well
# as e_machine and endianness before attempting to run a release asset.
fsr_usque_softfloat_elf() {
  fsr_usque_softfloat "$2" && fsr_opera_elf "$1" "$2" || return 1
  (
    if command -v hexdump >/dev/null 2>&1; then
      head -c 4096 "$1" | hexdump -v -e '1/1 "%u "'
    else
      od -An -v -tu1 -N 4096 "$1"
    fi
  ) | awk -v arch="$2" '
    function u(p,len,  i,r) {
      r=0
      for (i=0;i<len;i++) r=r*256+b[p+(arch=="mips" ? i : len-1-i)]
      return r
    }
    {for (i=1;i<=NF;i++) b[n++]=$i}
    END {
      if (n<52 || u(42,2)!=32) exit 1
      p=u(28,4); count=u(44,2)
      if (p<52 || !count || p+count*32>n) exit 1
      end=p+count*32
      for (;p<end;p+=32) {
        if (u(p,4)!=1879048195) continue  # 0x70000003
        off=u(p+4,4)
        if (++found!=1 || u(p+16,4)!=24 || off+24>n ||
            u(off,2)!=0 || b[off+2]!=32 || b[off+7]!=3) exit 1
      }
      if (found!=1) exit 1
    }'
}

# Only callers which established ownership may probe the installed file.
fsr_update_usque_current() {
  _repair=0
  _arch="$(fsr_detect_arch)"
  if _current="$(fsr_update_usque_version "$FSR_USQUE_BIN")"; then
    if fsr_usque_softfloat "$_arch" && ! fsr_usque_softfloat_elf "$FSR_USQUE_BIN" "$_arch"; then
      _repair=1
    fi
  else
    [ "$?" = 132 ] && fsr_usque_softfloat "$_arch" || return 1
    _current="SIGILL (132)"
    _repair=1
  fi
}

fsr_update_component_needed() {
  if [ "$1" = usque ] && [ "${_repair:-0}" = 1 ] &&
     { [ "$_current" = 'SIGILL (132)' ] || [ "${_current#v}" = "${2#v}" ]; }; then
    return 0
  fi
  fsr_update_newer "$2" "$_current"
}

fsr_update_usque_asset() {
  _arch="$(fsr_detect_arch)"
  case "$_arch" in
    mips|mipsle)
      [ "$UPD_REPO" = Dens777666555/fsr ] || return 5
      _archive="usque-linux-$_arch-softfloat"
      _manifest=SHA256SUMS-usque-softfloat ;;
    arm64|armv5|armv6|armv7|mips64|mips64le|amd64)
      [ "$UPD_REPO" = Diniboy1123/usque ] || return 5
      _archive="usque_${UPD_TAG#v}_linux_${_arch}.zip"
      _manifest=checksums.txt ;;
    *) return 5 ;;
  esac
  printf '%s' "$UPD_RELEASE" | jq -e --arg file "$_archive" --arg sums "$_manifest" '
    [.assets[].name] | (map(select(.==$file))|length)==1 and
    (map(select(.==$sums))|length)==1' >/dev/null 2>&1 || return 5
}

fsr_update_smartdns_version() {
  fsr_pkg_version smartdns
}

# Package hooks may stop or start the system service. Refuse an upgrade if
# another instance is active or the OpenWrt system instance is configured on.
fsr_update_dns_safe() {
  [ "$(fsr_smartdns_state)" != foreign ] || return 1
  _pids="$(pidof smartdns 2>/dev/null)" || [ "$?" = 1 ] || return 1
  for _pid in $_pids; do
    [ "$_pid" = "$(cat "$FSR_RUN/smartdns.pid" 2>/dev/null)" ] &&
      fsr_owns_smartdns "$_pid" || return 1
  done
  if [ "$FSR_PLATFORM" = openwrt ] && [ -f /etc/config/smartdns ]; then
    case "$(uci -q get 'smartdns.@smartdns[0].enabled' 2>/dev/null)" in
      0|off|no|false) ;;
      *) return 1 ;;
    esac
  fi
}

# The package index is shared with upgrades. Never race them or report a stale
# index as proof that the local version is current.
fsr_update_smartdns_latest() (
  fsr_update_lock || exit 3
  trap 'fsr_update_unlock' 0
  trap 'exit 1' HUP INT TERM
  fsr_pkg_update >/dev/null 2>&1 || exit 12
  fsr_pkg_available smartdns || exit 12
)

# Keep a failed check distinct from "up to date" in the unified modal.
fsr_update_github_item() {
  _available=false
  _failed=false
  _latest=""
  _current="$FSR_VERSION"
  _name="FSR Панель"
  if [ "$1" = usque ]; then _name="usque (MASQUE)"; fi
  if [ "$1" = usque ] && [ ! -x "$FSR_USQUE_BIN" ]; then
    _current="не найден"
    _note="usque не установлен"
  elif [ "$1" = usque ] && ! fsr_update_usque_owned; then
    _current="—"
    _note="FSR не управляет этим туннелем WARP"
  elif [ "$1" = usque ] && ! fsr_update_usque_current; then
    _current="—"
    _failed=true
    _note="Не удалось сравнить версии"
  elif ! fsr_update_release "$1"; then
    _note="Не удалось проверить GitHub API"
    _failed=true
  else
    _latest="$UPD_TAG"
    if fsr_update_component_needed "$1" "$_latest"; then
      if [ "$1" = usque ] && ! fsr_update_usque_asset; then
        _failed=true
        _note="Нет совместимого архива usque с контрольной суммой"
      else
        _available=true
        _note="Доступен релиз $_latest на GitHub"
      fi
    elif [ "$?" = 1 ]; then
      _note="Актуальная версия"
    else
      _failed=true
      _note="Не удалось сравнить версии"
    fi
  fi
  jq -cn --arg id "$1" --arg name "$_name" --arg current "$_current" \
    --arg latest "$_latest" --arg note "$_note" --argjson available "$_available" \
    --argjson failed "$_failed" \
    '{id:$id,name:$name,current:$current,latest:$latest,note:$note,available:$available,failed:$failed}'
}

fsr_update_dns_item() {
  _installed=false
  _available=false
  _failed=false
  _current="$(fsr_update_smartdns_version)" || _current=""
  _latest=""
  if [ -z "$_current" ]; then
    _note="Локальный SmartDNS не установлен (активен режим: $SMARTDNS_MODE)"
  else
    _installed=true
    if ! _latest="$(fsr_update_smartdns_latest)"; then
      _failed=true
      _note="Не удалось проверить обновления $FSR_PKG_MGR"
    elif [ -n "$_latest" ] && [ "$_latest" != "$_current" ]; then
      if fsr_update_dns_safe; then
        _available=true
        _note="Доступно обновление через $FSR_PKG_MGR"
      else
        _failed=true
        _note="System SmartDNS is active. Update the package manually."
      fi
    else
      _latest="$_current"
      _note="Актуальная версия"
    fi
  fi
  jq -cn --arg current "$_current" --arg latest "$_latest" --arg note "$_note" \
    --argjson installed "$_installed" --argjson available "$_available" --argjson failed "$_failed" \
    '{id:"smartdns",name:"SmartDNS",installed:$installed,version:$current,
      current:(if $installed then $current else "не найден" end),
      latest:$latest,note:$note,available:$available,failed:$failed}'
}

# CGI replaces this hook with require_checkpoint_and_arm. Run it immediately
# before mutation so a slow download never consumes the rollback window.
fsr_update_checkpoint() {
  UPD_CHECKPOINT="$(fsr_auto_checkpoint "$1")" && [ -n "$UPD_CHECKPOINT" ]
}

# fsr_curl is defined in scripts/lib.sh (sourced before this file).

fsr_update_download() {
  # $3 (legacy hard timeout) is intentionally ignored: --speed-time
  # replaces --max-time so slow-but-progressing downloads complete.
  # On direct failure, retry once via the WARP interface when it is up.
  # Verification (fsr_update_verify) still runs on the retried file.
  if fsr_curl --max-filesize "$2" -H 'User-Agent: FSR-Router' \
      -o "$UPD_WORK/$1" "$UPD_URL/$1" &&
     [ -s "$UPD_WORK/$1" ] && [ -f "$UPD_WORK/$1" ]; then
    return 0
  fi
  case "${USQUE_IFACE:-}" in ''|-*|*[!A-Za-z0-9_.-]*) return 1 ;; esac
  [ "${#USQUE_IFACE}" -le 15 ] || return 1
  fsr_warp_link_up "$USQUE_IFACE" || return 1
  fsr_curl --interface "$USQUE_IFACE" --max-filesize "$2" -H 'User-Agent: FSR-Router' \
    -o "$UPD_WORK/$1" "$UPD_URL/$1" &&
    [ -s "$UPD_WORK/$1" ] && [ -f "$UPD_WORK/$1" ]
}

fsr_update_verify() (
  cd "$UPD_WORK" || exit 1
  # Feed sha256sum exactly one safe, unambiguous filename. A remote checksum
  # list must not cause reads of arbitrary files or verify a different asset.
  awk -v file="$1" '
    { sub(/\r$/, "") }
    $2==file || $2==("*" file) {
      if (++n!=1 || NF!=2 || length($1)!=64 || $1 !~ /^[0-9a-fA-F]+$/) exit 1
      print tolower($1) "  " file
    }
    END {if(n!=1) exit 1}
  ' "$2" > checked || exit 1
  mv -f checked SHA256SUMS || exit 1
  sha256sum -c SHA256SUMS >/dev/null 2>&1
)

fsr_update_tar_safe() {
  # Both GNU tar and BusyBox can strip dangerous prefixes when listing.
  # Reject any warning as well as unsafe names, links, devices and special modes.
  LC_ALL=C tar -tvzf "$1" > "$UPD_WORK/members" 2> "$UPD_WORK/warnings" || return 1
  [ ! -s "$UPD_WORK/warnings" ] || return 1
  # D2K ships a flat tree with its own scripts/install.sh. Only the
  # installer requests that layout. FSR still requires its root installer.
  UPD_ROOT="$(LC_ALL=C awk -v layout="${2:-fsr}" '
    NF!=6 || $1 !~ /^[-d]/ || $1 ~ /[sS]/ || $3 !~ /^[0-9]+$/ {exit 1}
    {
      path=$NF
      if (index(path,"\\") || path !~ /^[a-zA-Z0-9_.\/+-]+$/ || path ~ /^\// || path ~ /\/\// ||
          path ~ /(^|\/)\.\.(\/|$)/) exit 1
      dir=(substr($1,1,1)=="d")
      if (!dir && path ~ /\/$/) exit 1
      sub(/^\.\//,"",path); sub(/\/$/,"",path)
      if (path ~ /(^|\/)\.(\/|$)/ || (path in seen)) exit 1
      seen[path]=dir
      if (path=="" && dir) next
      if (path ~ /(^|\/)install\.sh$/) {
        if (dir || installer++) exit 1
        if (layout=="d2k") {
          if (path!="scripts/install.sh") exit 1
          root="."
        } else if (path=="install.sh") root="."
        else if (path ~ /^fsr-[A-Za-z0-9][A-Za-z0-9_.+-]*\/install\.sh$/)
          root=substr(path,1,index(path,"/")-1)
        else exit 1
      }
      total+=$3
      if (total>67108864 || (layout=="d2k" && total>25165824) || NR>2048) exit 1
    }
    END {
      if (installer!=1) exit 1
      if (root!=".") {
        if ((root in seen) && !seen[root]) exit 1
        for (p in seen) if (p!="" && p!=root && index(p,root "/")!=1) exit 1
      }
      print root
    }
  ' "$UPD_WORK/members")" || return 1
  [ -n "$UPD_ROOT" ]
}

# Use the exact same preflight, extraction and syntax check in the release build.
fsr_update_stage_panel() {
  fsr_update_tar_safe "$1" || return 7
  mkdir "$UPD_WORK/panel" || return 9
  tar -xozf "$1" -C "$UPD_WORK/panel" 2> "$UPD_WORK/warnings" || return 7
  UPD_PANEL="$UPD_WORK/panel/$UPD_ROOT"
  [ ! -s "$UPD_WORK/warnings" ] && [ -d "$UPD_PANEL" ] && [ ! -L "$UPD_PANEL" ] &&
    [ -f "$UPD_PANEL/install.sh" ] && [ ! -L "$UPD_PANEL/install.sh" ] &&
    [ -s "$UPD_PANEL/install.sh" ] && sh -n "$UPD_PANEL/install.sh" 2>/dev/null || return 7
}

fsr_update_zip_safe() {
  # The upstream ZIP is flat. Even after validation we use -p for the one
  # executable, so no name supplied by the archive is used as a write path.
  LC_ALL=C unzip -l "$1" > "$UPD_WORK/members" 2> "$UPD_WORK/warnings" || return 1
  [ ! -s "$UPD_WORK/warnings" ] || return 1
  LC_ALL=C awk '
    /^Archive: / || /^[[:space:]]*Length[[:space:]]/ || /^[[:space:]]*---/ {next}
    NF==3 && $1 ~ /^[0-9]+$/ && $2 ~ /^[0-9]+$/ && $3 ~ /^files?$/ {count=$2; next}
    NF==0 {next}
    NF!=4 || $1 !~ /^[0-9]+$/ || $4 !~ /^[a-zA-Z0-9_][a-zA-Z0-9_.+-]*$/ {exit 1}
    { entries++ }
    $4=="usque" { if (++binary!=1 || $1<1 || $1>67108864) exit 1 }
    END { if (binary!=1 || !entries || entries!=count) exit 1 }
  ' "$UPD_WORK/members"
}

fsr_update_fetch() {
  fsr_update_download "$1" 33554432 35 || return 4
  fsr_update_download "$2" 1048576 10 || return 4
  fsr_update_verify "$1" "$2" || return 6
}

fsr_update_cleanup() {
  [ -z "$UPD_SWAP" ] || rm -rf "$UPD_SWAP"
  [ -z "$UPD_WORK" ] || rm -rf "$UPD_WORK"
  if [ "$UPD_DISCARD_PREV" = 1 ]; then rm -rf "$UPD_PREV"; fi
  fsr_update_unlock
}

# Only fixed state names and a validated release tag reach the status endpoint.
fsr_update_panel_status() {
  jq -cn --arg state "$1" --arg version "$UPD_TAG" --arg error "${2:-}" \
    --argjson ts "$(date +%s)" \
    '{state:$state,version:$version,ts:$ts,error:(if $error=="" then null else $error end)}' \
    > "$FSR_RUN/updater.status.$$" &&
    mv -f "$FSR_RUN/updater.status.$$" "$FSR_RUN/updater.status"
}

# The template and optional firewall hook are deployed outside FSR_SHARE.
# Include the callbacks installed outside FSR_SHARE on either platform.
fsr_update_extra_files() {
  _op="$1"
  set --
  if [ "$FSR_PLATFORM" = keenetic_entware ]; then
    set -- "$FSR_ETC/lighttpd.conf.template" /opt/etc/ndm/netfilter.d/114-fsr-fw.sh
    if fsr_usque_owned; then set -- "$@" /opt/etc/init.d/S97usque; fi
  fi
  if fsr_usque_owned; then
    set -- "$@" "$FSR_USQUE_DIR/on-connect.sh" "$FSR_USQUE_DIR/on-disconnect.sh"
  fi
  for _asset do
    _saved="$UPD_PREV/${_asset##*/}"
    if [ "$_op" = save ]; then
      [ ! -L "$_asset" ] || return 1
      if [ -e "$_asset" ]; then
        [ -f "$_asset" ] && cp -p "$_asset" "$_saved" || return 1
      fi
    elif [ -f "$_saved" ]; then
      fsr_restore_file "$_saved" "$_asset" || return 1
    else
      rm -f "$_asset" || return 1
    fi
  done
}

fsr_update_save_panel() {
  # Refuse to overwrite a snapshot left for manual recovery.
  [ -d "$FSR_SHARE" ] && [ ! -L "$FSR_SHARE" ] &&
    [ -f "$FSR_BIN/fsr" ] && [ ! -L "$FSR_BIN/fsr" ] &&
    [ -f "$FSR_INIT" ] && [ ! -L "$FSR_INIT" ] || return 1
  mkdir "$UPD_PREV" || return 1
  UPD_DISCARD_PREV=1
  cp -Rp "$FSR_SHARE" "$UPD_PREV/share" &&
    cp -p "$FSR_BIN/fsr" "$UPD_PREV/fsr" &&
    cp -p "$FSR_INIT" "$UPD_PREV/init" &&
    fsr_update_extra_files save
}

# The old snapshot may predate LuCI. Never source a helper from the failed
# tree or use the paths listed in its receipt as deletion targets.
fsr_update_clean_luci() (
  _receipt="$1/luci.sha256"
  [ "$FSR_PLATFORM" = openwrt ] && [ ! -L "$1" ] &&
    [ -f "$_receipt" ] && [ ! -L "$_receipt" ] || exit 0
  for _file in /usr/share/luci/menu.d/luci-app-fsr.json /www/luci-static/resources/view/fsr.js; do
    [ -f "$_file" ] && [ ! -L "$_file" ] && [ "$(readlink -f "$_file")" = "$_file" ] || continue
    _digest="$(sha256sum "$_file")" || exit 1
    if grep -Fxq "$_digest" "$_receipt"; then
      rm -f "$_file" || exit 1
    else
      [ "$?" = 1 ] || exit 1
    fi
  done
  set +f
  for _cache in /tmp/luci-indexcache*; do
    if [ -f "$_cache" ] || [ -L "$_cache" ]; then rm -f "$_cache" || exit 1; fi
  done
)

fsr_update_restore_panel() (
  # Replace the whole tree, including deleted files and excluding new ones.
  # Prepare on the target volume before moving the failed installation aside.
  _dir="$(mktemp -d "$FSR_SHARE.restore.XXXXXX")" || exit 1
  trap 'rm -rf "$_dir"' 0
  cp -Rp "$UPD_PREV/share" "$_dir/share" || exit 1
  # An older install may have captured mode 0600 under umask 077.
  fsr_panel_permissions "$_dir/share/www" || exit 1
  if [ -e "$FSR_SHARE" ] || [ -L "$FSR_SHARE" ]; then
    mv "$FSR_SHARE" "$_dir/failed" || exit 1
  fi
  if ! mv "$_dir/share" "$FSR_SHARE"; then
    if [ -d "$_dir/failed" ]; then mv "$_dir/failed" "$FSR_SHARE" || trap - 0; fi
    exit 1
  fi
  fsr_restore_file "$UPD_PREV/fsr" "$FSR_BIN/fsr" &&
    fsr_restore_file "$UPD_PREV/init" "$FSR_INIT" &&
    fsr_update_extra_files restore || exit 1
  _luci_rc=0
  if [ "$FSR_PLATFORM" = openwrt ] && [ -f "$_dir/failed/luci.sha256" ]; then
    fsr_update_clean_luci "$_dir/failed" || _luci_rc=1
    if [ -f "$FSR_SHARE/luci.sha256" ] && [ -f "$FSR_SCRIPTS/luci.sh" ] && [ ! -L "$FSR_SCRIPTS/luci.sh" ]; then
      . "$FSR_SCRIPTS/luci.sh"
      fsr_luci_sync "$FSR_PORT" || _luci_rc=1
    fi
  fi
  # Still restart the panel on a LuCI error. Keep the backup for recovery.
  umask 022
  # The recovery worker ignores termination while restoring the snapshot.
  # Do not pass SIG_IGN on to services launched by the init script.
  (trap - INT TERM; exec "$FSR_INIT" restart) || exit 1
  if [ "$_luci_rc" != 0 ]; then
    fsr_log "LuCI: failed to restore menu during panel recovery"
    exit 1
  fi
)

fsr_update_panel_ready() (
  case "$FSR_PORT" in ''|*[!0-9]*) exit 1 ;; esac
  umask 077
  _body="$(mktemp "$FSR_RUN/health.XXXXXX")" || exit 1
  trap 'rm -f "$_body"' 0
  _url="http://127.0.0.1:$FSR_PORT/cgi-bin/api.cgi?action=status&lite=1"
  _deadline=$(( $(date +%s) + 10 ))
  # Require exactly one status document. During recovery the previous
  # release may have a different version, but it must still report success.
  for _try in 1 2 3 4 5 6 7 8 9 10; do
    _left=$(( _deadline - $(date +%s) ))
    [ "$_left" -gt 0 ] || break
    [ "$_left" -le 3 ] || _left=3
    : > "$_body" || exit 1
    if _code="$(curl -q -sS --noproxy '*' -m "$_left" -o "$_body" -w '%{http_code}' "$_url")" &&
       [ "$_code" = 200 ] && jq -se --arg v "${1:-}" '
         length == 1 and (.[0] | type == "object" and .ok == true and ($v == "" or .version == $v))
       ' < "$_body" >/dev/null 2>&1; then
      exit 0
    fi
    [ "$(date +%s)" -lt "$_deadline" ] || break
    sleep 1
  done
  exit 1
)

fsr_update_recover_panel() {
  trap '' INT TERM
  echo "FSR $UPD_TAG: $1, restoring the previous installation"
  if fsr_update_restore_panel && fsr_update_panel_ready "$FSR_VERSION"; then
    UPD_DISCARD_PREV=1
    fsr_update_panel_status rolled_back "$1"
    fsr_log "updater: FSR $UPD_TAG failed ($1), previous program restored"
    echo "FSR: previous program restored and verified"
  else
    fsr_update_panel_status recovery_failed "$1"
    fsr_log "updater: FSR $UPD_TAG failed ($1), manual recovery required from $UPD_PREV"
    echo "FSR: recovery failed, snapshot retained in $UPD_PREV"
  fi
  exit 1
}

fsr_update_panel() {
  fsr_update_release fsr || return 4
  fsr_update_newer "$UPD_TAG" "$FSR_VERSION" || return 10
  _archive="fsr-$UPD_TAG.tar.gz"
  fsr_update_fetch "$_archive" SHA256SUMS || return $?
  fsr_update_stage_panel "$UPD_WORK/$_archive" || return $?
  fsr_update_checkpoint "Перед обновлением FSR" || return 8
  : > "$FSR_RUN/updater.log" || return 9
  if ! fsr_update_save_panel >> "$FSR_RUN/updater.log" 2>&1; then
    fsr_update_panel_status snapshot_failed snapshot_failed
    fsr_log "updater: FSR snapshot failed, installation cancelled"
    return 9
  fi
  fsr_update_panel_status installing || return 9
  # The detached worker owns the snapshot and lock until verification or
  # recovery completes. It runs the old, already loaded shell functions.
  (
    trap '' HUP
    trap 'fsr_update_cleanup' 0
    UPD_DISCARD_PREV=0
    trap 'fsr_update_recover_panel interrupted' INT TERM
    sleep 1
    if ! (cd "$UPD_PANEL" && umask 022 && FSR_SELF_UPDATE=1 sh install.sh --adopt); then
      fsr_update_recover_panel install_failed
    fi
    fsr_panel_permissions "$FSR_WWW" || fsr_update_recover_panel install_failed
    fsr_update_panel_ready "${UPD_TAG#v}" || fsr_update_recover_panel http_failed
    trap '' INT TERM
    UPD_DISCARD_PREV=1
    fsr_update_panel_status installed
    fsr_log "updater: FSR $UPD_TAG installed, panel version verified"
  ) </dev/null >> "$FSR_RUN/updater.log" 2>&1 &
  trap - 0 HUP INT TERM
}

# Both install and update stage the verified executable on the target
# filesystem. In particular a MIPS asset is never treated as an upstream ZIP.
fsr_update_usque_stage() {
  fsr_update_usque_asset || return 5
  fsr_update_fetch "$_archive" "$_manifest" || return $?
  if fsr_usque_softfloat "$_arch"; then
    fsr_usque_softfloat_elf "$UPD_WORK/$_archive" "$_arch" || return 7
  else
    fsr_update_zip_safe "$UPD_WORK/$_archive" || return 7
  fi
  UPD_SWAP="$(mktemp -d "$FSR_USQUE_BIN.update.XXXXXX")" || return 9
  if fsr_usque_softfloat "$_arch"; then
    cp "$UPD_WORK/$_archive" "$UPD_SWAP/usque" || return 9
  else
    unzip -p "$UPD_WORK/$_archive" usque > "$UPD_SWAP/usque" 2>/dev/null || return 7
  fi
  [ -s "$UPD_SWAP/usque" ] && chmod 755 "$UPD_SWAP/usque" || return 9
  _candidate="$(fsr_update_usque_version "$UPD_SWAP/usque")" || return 7
  [ "${_candidate#v}" = "${UPD_TAG#v}" ] || return 7
}

fsr_update_usque() {
  fsr_update_usque_owned || return 5
  fsr_update_usque_current || return 5
  fsr_update_release usque || return 4
  fsr_update_component_needed usque "$UPD_TAG" || return 10
  fsr_update_usque_stage || return $?
  fsr_update_checkpoint "Перед обновлением usque" || return 8
  ln "$FSR_USQUE_BIN" "$UPD_SWAP/previous" 2>/dev/null ||
    cp -p "$FSR_USQUE_BIN" "$UPD_SWAP/previous" || return 9
  mv -f "$UPD_SWAP/usque" "$FSR_USQUE_BIN" || return 9
  if ! fsr_restart_usque >/dev/null 2>&1; then
    if ! mv -f "$UPD_SWAP/previous" "$FSR_USQUE_BIN"; then
      fsr_log "updater: recovery required, old usque saved in $UPD_SWAP/previous"
      UPD_SWAP=""
      return 13
    fi
    fsr_restart_usque >/dev/null 2>&1 || return 13
    return 11
  fi
  fsr_log "updater: usque $UPD_TAG installed"
}

fsr_update_dns_socket() {
  [ "$(fsr_smartdns_state)" = owned ]
}

fsr_update_smartdns() {
  _before="$(fsr_update_smartdns_version)" && [ -n "$_before" ] || return 5
  fsr_update_dns_safe || return 14
  fsr_update_checkpoint "Перед обновлением SmartDNS" || return 8
  (umask 022; fsr_pkg_update) >/dev/null 2>&1 || return 15
  fsr_update_dns_safe || return 14
  (umask 022; fsr_pkg_upgrade smartdns) >/dev/null 2>&1 || return 12
  _after="$(fsr_update_smartdns_version)" && [ -n "$_after" ] || return 18
  if [ "$_after" = "$_before" ]; then
    fsr_log "updater: SmartDNS version unchanged ($_before)"
    return 16
  fi
  if [ "$SMARTDNS_MODE" = local ] && [ "$MOD_SMARTDNS" = 1 ]; then
    "$FSR_SCRIPTS/smartdns-sync.sh" apply >/dev/null 2>&1 || return 11
    for _try in 1 2 3; do
      if fsr_update_dns_socket; then break; fi
      if [ "$_try" = 3 ]; then
        fsr_log "updater: SmartDNS $_after missing local UDP socket"
        return 17
      fi
      sleep 1
    done
  fi
  fsr_log "updater: SmartDNS upgraded from $_before to $_after"
}

# Validate the target architecture before making an unexecuted raw asset
# available. ELF class, endianness, type, e_machine and e_version must agree.
fsr_opera_elf() {
  case "$2" in arm64|armv7|mipsle|mips) ;; *) return 1 ;; esac
  (
    if command -v hexdump >/dev/null 2>&1; then
      head -c 24 "$1" 2>/dev/null | hexdump -v -e '1/1 "%u "'
    else
      od -An -v -tu1 -N 24 "$1" 2>/dev/null
    fi
  ) | awk -v arch="$2" '
    {for (i=1; i<=NF; i++) b[++n]=$i}
    END {
      if (n!=24 || b[1]!=127 || b[2]!=69 || b[3]!=76 || b[4]!=70 || b[7]!=1) exit 1
      if (b[5]!=(arch=="arm64"?2:1) || b[6]!=(arch=="mips"?2:1)) exit 1
      if (arch=="mips") {
        if (b[17]!=0 || (b[18]!=2 && b[18]!=3) || b[19]!=0 || b[20]!=8 ||
            b[21]+b[22]+b[23]!=0 || b[24]!=1) exit 1
      } else {
        machine=(arch=="arm64"?183:(arch=="armv7"?40:8))
        if ((b[17]!=2 && b[17]!=3) || b[18]!=0 || b[19]!=machine || b[20]!=0 ||
            b[21]!=1 || b[22]+b[23]+b[24]!=0) exit 1
      }
    }'
}

fsr_opera_checksum() {
  # Prefer the release asset digest. Do not accept malformed or mismatched
  # published checksums as an excuse to fall back to size and ELF alone.
  OPERA_VERIFIED=false
  _digest="$(printf '%s' "$_meta" | jq -er '
    if .digest==null then "-" else .digest |
      select(type=="string" and startswith("sha256:") and length==71 and
        (explode|all(.>=33 and .<=126))) end')" || return 6
  if [ "$_digest" != - ]; then
    printf '%s  %s\n' "${_digest#sha256:}" "$_asset" > "$UPD_WORK/digest" || return 9
    fsr_update_verify "$_asset" digest || return 6
    OPERA_VERIFIED=true
  fi
  _sum="$(printf '%s' "$UPD_RELEASE" | jq -er --arg file "$_asset" '
    [.assets[].name | select(.=="SHA256SUMS" or .=="SHA256SUMS.txt" or .=="checksums.txt" or
      .=="sha256sums.txt" or .==($file+".sha256") or .==($file+".sha256sum"))] |
    if length==0 then "-" elif length==1 then .[0] else empty end')" || return 6
  if [ "$_sum" != - ]; then
    fsr_update_download "$_sum" 1048576 10 || return 4
    case "$_sum" in
      "$_asset".sha256|"$_asset".sha256sum)
        awk -v file="$_asset" 'NF==1 {print $1 "  " file; next} {print}' "$UPD_WORK/$_sum" > "$UPD_WORK/sum" || return 6
        _sum=sum ;;
    esac
    fsr_update_verify "$_asset" "$_sum" || return 6
    OPERA_VERIFIED=true
  fi
}

# Optional, only on explicit Opera installation. Entware ships an enabled
# sample service. Disable only the stock script created by this install,
# never an existing S99 or a user's separate HEV instance.
fsr_install_hev() (
  fsr_hev_binary && exit 0
  command -v "$FSR_PKG_MGR" >/dev/null 2>&1 || exit 1
  init="${FSR_INIT%/*}/S99hev-socks5-tunnel"
  fresh=0
  if [ "$FSR_PLATFORM" = keenetic_entware ]; then
    [ ! -e "$init" ] && [ ! -L "$init" ] || exit 1
    if fsr_pkg_installed hev-socks5-tunnel; then exit 1
    else [ "$?" = 1 ] || exit 1; fi
    fresh=1
  fi
  fsr_pkg_install hev-socks5-tunnel </dev/null >/dev/null 2>&1 || exit 1
  if [ "$fresh" = 1 ] && [ -f "$init" ] && [ ! -L "$init" ] &&
     grep -qx 'PROCS=hev-socks5-tunnel' "$init" &&
     grep -Fqx 'ARGS="/opt/etc/$PROCS/main.yml"' "$init" &&
     grep -qx 'ENABLED=yes' "$init"; then
    tmp="$(mktemp "$init.XXXXXX")" || exit 1
    trap 'rm -f "$tmp"' 0
    sed 's/^ENABLED=yes$/ENABLED=no/' "$init" > "$tmp" &&
      chmod 755 "$tmp" && mv -f "$tmp" "$init" || {
        fsr_log "Opera: check Entware S99hev-socks5-tunnel autostart"
        exit 1
      }
  fi
  fsr_hev_binary
)

fsr_update_opera() {
  case "$FSR_PLATFORM" in openwrt|keenetic_entware) ;; *) return 5 ;; esac
  _target="$FSR_SBIN/opera-proxy"
  for _existing in "$_target" "$FSR_BIN/opera-proxy"; do
    [ ! -e "$_existing" ] && [ ! -L "$_existing" ] || return 19
  done
  _arch="$(fsr_detect_arch)"
  case "$_arch" in armv7) _suffix=arm ;; arm64|mipsle|mips) _suffix="$_arch" ;; *) return 5 ;; esac
  _asset="opera-proxy.linux-$_suffix"
  fsr_update_release opera || return 4
  # Construct downloads from a fixed repo and a validated tag. Never use an
  # arbitrary browser_download_url or accept two assets with the same name.
  _meta="$(printf '%s' "$UPD_RELEASE" | jq -ec --arg name "$_asset" --arg url "$UPD_URL/$_asset" '
    [.assets[] | select(.name==$name)] | select(length==1) | .[0] |
    select(.state=="uploaded" and .browser_download_url==$url and
      (.size|type)=="number" and .size==(.size|floor) and .size>=65536 and .size<=16777216)
  ' 2>/dev/null)" || return 20
  _size="$(printf '%s' "$_meta" | jq -r .size)" || return 20
  fsr_update_download "$_asset" "$_size" 35 || return 4
  _file="$UPD_WORK/$_asset"
  [ "$(wc -c < "$_file" | tr -d ' ')" = "$_size" ] && fsr_opera_elf "$_file" "$_arch" || return 20
  fsr_opera_checksum || return $?
  fsr_update_checkpoint "Перед установкой Opera Proxy" || return 8
  # UPD_WORK is a private directory on the target filesystem. A hard link
  # publishes the complete file atomically and never replaces an existing file.
  chmod 755 "$_file" || return 9
  [ ! -e "$_target" ] && [ ! -L "$_target" ] || return 19
  ln "$_file" "$_target" && [ -f "$_target" ] || return 9
  fsr_install_hev || fsr_log "Opera: optional hev-socks5-tunnel unavailable, using local proxy"
  fsr_log "Opera Proxy $UPD_TAG installed ($_arch, SHA-256 verified=$OPERA_VERIFIED)"
}

# Only the fixed release repository, exact asset and its verified digest.
# Keep supporting a combined release manifest and the CI artifact's own list.
fsr_update_warp_cli() {
  fsr_usque_managed || return 5
  _arch="$(fsr_detect_arch)"
  case "$_arch" in arm64|armv7|mips|mipsle) ;; *) return 5 ;; esac
  _target="$FSR_SBIN/warp-cli"
  [ ! -e "$_target" ] && [ ! -L "$_target" ] || return 19
  _asset="warp-cli-linux-$_arch"
  fsr_update_release fsr || return 4
  _size="$(printf '%s' "$UPD_RELEASE" | jq -er --arg name "$_asset" --arg url "$UPD_URL/$_asset" '
    [.assets[] | select(.name==$name)] | select(length==1) | .[0] |
    select(.state=="uploaded" and .browser_download_url==$url) | .size |
    select(type=="number" and .==floor and .>=65536 and .<=33554432)' 2>/dev/null)" || return 20
  _sum="$(printf '%s' "$UPD_RELEASE" | jq -er --arg url "$UPD_URL/" '
    [.assets[] | select(.name=="SHA256SUMS-warp-cli")] as $split |
    (if ($split|length)>0 then $split else [.assets[] | select(.name=="SHA256SUMS")] end) |
    select(length==1) | .[0] | select(.state=="uploaded" and .browser_download_url==($url+.name)) |
    .name' 2>/dev/null)" || return 6
  fsr_update_download "$_asset" "$_size" 35 && fsr_update_download "$_sum" 1048576 10 || return 4
  fsr_update_verify "$_asset" "$_sum" || return 6
  _file="$UPD_WORK/$_asset"
  [ "$(wc -c < "$_file" | tr -d ' ')" = "$_size" ] && fsr_opera_elf "$_file" "$_arch" || return 20
  fsr_update_checkpoint "Перед установкой warp-cli" || return 8
  chmod 755 "$_file" || return 9
  [ ! -e "$_target" ] && [ ! -L "$_target" ] || return 19
  ln "$_file" "$_target" && [ -f "$_target" ] || return 9
  fsr_log "warp-cli $UPD_TAG installed ($_arch, SHA-256 verified)"
}

fsr_update_run() {
  case "${1:-}" in fsr|usque|smartdns|opera|warp-cli) ;; *) return 2 ;; esac
  fsr_ensure_run_dir || return 9
  fsr_update_lock || return 3
  fsr_update_locked "$1"
}

# Both the CLI and the CGI dispatcher already own update.lock here.
fsr_update_locked() {
  umask 077
  unset TAR_OPTIONS UNZIP UNZIPOPT ZIPINFO ZIPINFOOPT
  UPD_PREV="$FSR_RUN/prev-fsr"
  UPD_DISCARD_PREV=0
  UPD_WORK=""
  UPD_SWAP=""
  trap 'fsr_update_cleanup' 0
  trap 'exit 1' HUP INT TERM
  [ ! -f "$FSR_RUN/arm.state" ] || return 3
  if fsr_d2k_busy; then return 3; fi
  fsr_load_conf
  if [ "$1" != smartdns ]; then
    if [ "$1" = opera ] || [ "$1" = warp-cli ]; then
      [ -d "$FSR_SBIN" ] && [ ! -L "$FSR_SBIN" ] || return 9
      UPD_WORK="$(mktemp -d "$FSR_SBIN/.$1.XXXXXX")" || return 9
    else
      UPD_WORK="$(mktemp -d "$FSR_RUN/update.XXXXXX")" || return 9
    fi
    command -v sha256sum >/dev/null 2>&1 || return 6
  fi
  case "$1" in
    fsr) fsr_update_panel ;;
    usque) fsr_update_usque ;;
    smartdns) fsr_update_smartdns ;;
    opera) fsr_update_opera ;;
    warp-cli) fsr_update_warp_cli ;;
  esac
}

if [ "${0##*/}" = updater.sh ]; then
  SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
  . "${FSR_LIB:-$SCRIPT_DIR/lib.sh}"
  if [ "$#" != 1 ]; then echo "Usage: $0 {fsr|usque|smartdns|opera|warp-cli}" >&2; exit 2; fi
  if fsr_update_run "$1"; then
    if [ "$1" = fsr ]; then echo "FSR update started. See $FSR_RUN/updater.log"; fi
    if [ "$1" = opera ]; then echo "Opera Proxy installed, SHA-256 verified=$OPERA_VERIFIED"; fi
  else
    _rc=$?
    echo "FSR updater: $1 failed (code $_rc)" >&2
    exit "$_rc"
  fi
fi
