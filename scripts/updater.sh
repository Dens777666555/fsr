#!/bin/sh
# Shared by the three CLI commands and api.cgi. No caller-supplied URLs or paths.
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
    usque) UPD_REPO=Diniboy1123/usque ;;
    *) return 2 ;;
  esac
  UPD_RELEASE="$(curl -q -fsSL --proto '=https' --proto-redir '=https' -m 5 \
    -H 'User-Agent: FSR-Router' "https://api.github.com/repos/$UPD_REPO/releases/latest" 2>/dev/null)" || return 4
  UPD_TAG="$(printf '%s' "$UPD_RELEASE" | jq -ser '
    select(length==1) | .[0] | select(.draft!=true and .prerelease!=true)
    | .tag_name | select(type=="string" and length>0 and length<128)
    | select((explode | all(.>=33 and .<=126)))' 2>/dev/null)" || return 4
  fsr_update_newer "$UPD_TAG" "0.0.0" || [ "$?" = 1 ] || return 4
  UPD_URL="https://github.com/$UPD_REPO/releases/download/$UPD_TAG"
}

fsr_update_usque_owned() {
  fsr_usque_managed && [ -f "$FSR_USQUE_BIN" ] && [ -x "$FSR_USQUE_BIN" ] &&
    [ ! -L "$FSR_USQUE_BIN" ]
}

fsr_update_usque_version() {
  _output="$("$1" version 2>/dev/null)" || return 1
  printf '%s\n' "$_output" | awk 'NR==1 {sub(/\r$/, ""); if (!NF) exit 1; print $NF; exit}'
}

fsr_update_usque_asset() {
  _arch="$(fsr_detect_arch)"
  case "$_arch" in arm64|armv5|armv6|armv7|mips|mipsle|mips64|mips64le|amd64) ;; *) return 5 ;; esac
  _archive="usque_${UPD_TAG#v}_linux_${_arch}.zip"
  printf '%s' "$UPD_RELEASE" | jq -e --arg file "$_archive" '
    [.assets[].name] | (map(select(.==$file))|length)==1 and
    (map(select(.=="checksums.txt"))|length)==1' >/dev/null 2>&1 || return 5
}

fsr_update_smartdns_version() {
  # An opkg record can remain after package removal.
  _status="$(opkg status smartdns 2>/dev/null)" || return 1
  printf '%s\n' "$_status" | awk '
    /^Status:/ {installed=($NF=="installed")}
    /^Version:/ {version=$2}
    END {if(installed && version!="") print version}'
}

# Package hooks may stop or start the system service. Refuse an upgrade if
# another instance is active or the OpenWrt system instance is configured on.
fsr_update_dns_safe() {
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
  mkdir "$FSR_RUN/updater.lock" 2>/dev/null || exit 3
  trap 'rmdir "$FSR_RUN/updater.lock" 2>/dev/null || true' 0
  trap 'exit 1' HUP INT TERM
  opkg update >/dev/null 2>&1 || exit 12
  _upgrades="$(opkg list-upgradable 2>/dev/null)" || exit 12
  printf '%s\n' "$_upgrades" | awk '$1=="smartdns" && NF>=5 {print $NF; exit}'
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
  elif [ "$1" = usque ] && ! _current="$(fsr_update_usque_version "$FSR_USQUE_BIN")"; then
    _current="—"
    _failed=true
    _note="Не удалось сравнить версии"
  elif ! fsr_update_release "$1"; then
    _note="Не удалось проверить GitHub API"
    _failed=true
  else
    _latest="$UPD_TAG"
    if fsr_update_newer "$_latest" "$_current"; then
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
  _current="$(fsr_update_smartdns_version)"
  _latest=""
  if [ -z "$_current" ]; then
    _note="Локальный SmartDNS не установлен (активен режим: $SMARTDNS_MODE)"
  else
    _installed=true
    if ! _latest="$(fsr_update_smartdns_latest)"; then
      _failed=true
      _note="Не удалось проверить обновления opkg"
    elif [ -n "$_latest" ] && [ "$_latest" != "$_current" ]; then
      if fsr_update_dns_safe; then
        _available=true
        _note="Доступно обновление через opkg"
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

fsr_update_download() {
  curl -q -fsSL --proto '=https' --proto-redir '=https' --max-filesize "$2" \
    -m "$3" -H 'User-Agent: FSR-Router' -o "$UPD_WORK/$1" "$UPD_URL/$1" 2>/dev/null &&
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
  LC_ALL=C awk '
    NF!=6 || $1 !~ /^[-d]/ || $1 ~ /[sS]/ || $3 !~ /^[0-9]+$/ {exit 1}
    {
      path=$NF
      if (index(path,"\\") || path ~ /^\// || path ~ /(^|\/)\.\.(\/|$)/) exit 1
      if (path !~ /^[a-zA-Z0-9_.\/+-]+$/) exit 1
      sub(/^\.\//,"",path); sub(/\/$/,"",path)
      if (path ~ /(^|\/)\.(\/|$)/ || path ~ /\/\// || seen[path]++) exit 1
      if (path=="install.sh" && substr($1,1,1)=="-") installer=1
      total+=$3
      if (total>67108864 || NR>2048) exit 1
    }
    END {if (!installer) exit 1}
  ' "$UPD_WORK/members"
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
  rmdir "$FSR_RUN/updater.lock" 2>/dev/null || true
}

fsr_update_panel() {
  fsr_update_release fsr || return 4
  fsr_update_newer "$UPD_TAG" "$FSR_VERSION" || return 10
  _archive="fsr-$UPD_TAG.tar.gz"
  fsr_update_fetch "$_archive" SHA256SUMS || return $?
  fsr_update_tar_safe "$UPD_WORK/$_archive" || return 7
  mkdir "$UPD_WORK/panel" || return 9
  tar -xozf "$UPD_WORK/$_archive" -C "$UPD_WORK/panel" 2> "$UPD_WORK/warnings" || return 7
  [ ! -s "$UPD_WORK/warnings" ] && [ -s "$UPD_WORK/panel/install.sh" ] &&
    sh -n "$UPD_WORK/panel/install.sh" 2>/dev/null || return 7
  fsr_update_checkpoint "Перед обновлением FSR" || return 8
  # Hand ownership of staging and the lock to a detached subshell. Never keep
  # CGI pipes open while the installer replaces the files and restarts HTTP.
  : > "$FSR_RUN/updater.log" || return 9
  (
    trap '' HUP
    trap 'fsr_update_cleanup' 0
    trap 'exit 1' INT TERM
    cd "$UPD_WORK/panel" || exit 1
    sleep 1
    umask 022
    if FSR_SELF_UPDATE=1 sh install.sh --adopt; then
      fsr_log "updater: FSR $UPD_TAG installed"
    else
      fsr_log "updater: FSR $UPD_TAG installation failed (see $FSR_RUN/updater.log)"
      exit 1
    fi
  ) </dev/null >> "$FSR_RUN/updater.log" 2>&1 &
  trap - 0 HUP INT TERM
}

fsr_update_usque() {
  fsr_update_usque_owned || return 5
  _current="$(fsr_update_usque_version "$FSR_USQUE_BIN")" || return 5
  fsr_update_release usque || return 4
  fsr_update_newer "$UPD_TAG" "$_current" || return 10
  fsr_update_usque_asset || return 5
  fsr_update_fetch "$_archive" checksums.txt || return $?
  fsr_update_zip_safe "$UPD_WORK/$_archive" || return 7

  # Keep both rename operations on the target filesystem, including Entware
  # installations where /tmp and /opt are mounted on different devices.
  UPD_SWAP="$(mktemp -d "$FSR_USQUE_BIN.update.XXXXXX")" || return 9
  unzip -p "$UPD_WORK/$_archive" usque > "$UPD_SWAP/usque" 2>/dev/null || return 7
  [ -s "$UPD_SWAP/usque" ] && chmod 755 "$UPD_SWAP/usque" || return 9
  _candidate="$(fsr_update_usque_version "$UPD_SWAP/usque")" || return 7
  [ "${_candidate#v}" = "${UPD_TAG#v}" ] || return 7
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

fsr_update_smartdns() {
  [ -n "$(fsr_update_smartdns_version)" ] || return 5
  fsr_update_dns_safe || return 14
  fsr_update_checkpoint "Перед обновлением SmartDNS" || return 8
  (umask 022; opkg update) >/dev/null 2>&1 || return 15
  fsr_update_dns_safe || return 14
  (umask 022; opkg upgrade smartdns) >/dev/null 2>&1 || return 12
  if [ "$SMARTDNS_MODE" = local ] && [ "$MOD_SMARTDNS" = 1 ]; then
    "$FSR_SCRIPTS/smartdns-sync.sh" apply >/dev/null 2>&1 || return 11
  fi
  fsr_log "updater: SmartDNS package upgraded"
}

fsr_update_run() {
  case "${1:-}" in fsr|usque|smartdns) ;; *) return 2 ;; esac
  umask 077
  unset TAR_OPTIONS UNZIP UNZIPOPT ZIPINFO ZIPINFOOPT
  fsr_ensure_run_dir || return 9
  mkdir "$FSR_RUN/updater.lock" 2>/dev/null || return 3
  UPD_WORK=""
  UPD_SWAP=""
  trap 'fsr_update_cleanup' 0
  trap 'exit 1' HUP INT TERM
  [ ! -f "$FSR_RUN/arm.state" ] || return 3
  fsr_load_conf
  if [ "$1" != smartdns ]; then
    UPD_WORK="$(mktemp -d "$FSR_RUN/update.XXXXXX")" || return 9
    command -v sha256sum >/dev/null 2>&1 || return 6
  fi
  case "$1" in
    fsr) fsr_update_panel ;;
    usque) fsr_update_usque ;;
    smartdns) fsr_update_smartdns ;;
  esac
}

if [ "${0##*/}" = updater.sh ]; then
  SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
  . "${FSR_LIB:-$SCRIPT_DIR/lib.sh}"
  if [ "$#" != 1 ]; then echo "Usage: $0 {fsr|usque|smartdns}" >&2; exit 2; fi
  if fsr_update_run "$1"; then
    if [ "$1" = fsr ]; then echo "FSR update started. See $FSR_RUN/updater.log"; fi
  else
    _rc=$?
    echo "FSR updater: $1 failed (code $_rc)" >&2
    exit "$_rc"
  fi
fi
