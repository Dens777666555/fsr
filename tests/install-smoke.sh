#!/bin/sh
# Offline chroot smoke test. No mounts or host services used. Requires busybox-static.
set -eu
[ "$(readlink /proc/self/ns/net)" != "${1:?run via tests/linux-netns.sh}" ] || exit 1
root="$(mktemp -d)"
trap 'rm -rf "$root"' 0
mkdir -p "$root/bin" "$root/sbin" "$root/usr/bin" "$root/usr/sbin" "$root/etc/init.d" \
  "$root/etc/config" "$root/etc/ssl/certs" "$root/lib/functions" "$root/tmp" "$root/dev" "$root/src" \
  "$root/proc/net"
cp "$(command -v busybox)" "$root/bin/busybox"
for app in sh cat chmod basename cp date dirname grep sort head tail cut awk sed ls \
           ip mv rm tr ln mkdir rmdir mktemp env tar gzip unzip sha256sum uname wc sleep touch readlink; do
  ln -s busybox "$root/bin/$app"
done
cp -R scripts etc bin www uninstall.sh "$root/src/"
# Some ash builds resolve applets internally even with a fixture on PATH.
# Pin just df in the test shell. Keep the actual install script byte-for-byte.
cp install.sh "$root/src/installer"
cat > "$root/src/install.sh" <<'INSTALL'
#!/bin/sh
df() { /bin/df "$@"; }
. /src/installer
INSTALL
run_image() {
  env -i PATH=/usr/sbin:/usr/bin:/sbin:/bin chroot "$root" "$@"
}
: > "$root/dev/null"
printf '%032d' 1 > "$root/dev/urandom"
printf '23.05\n' > "$root/etc/openwrt_release"
memory() {
  printf 'MemTotal: %d kB\nMemFree: 65536 kB\n' "$(($1 * 1024))" > "$root/proc/meminfo"
}
memory 256
mkdir "$root/overlay"
cat > "$root/bin/df" <<'DF'
#!/bin/sh
[ "$1" = -kP ] || exit 1
echo 'Filesystem 1024-blocks Used Available Capacity Mounted'
echo "flash 500000 100000 $(cat /tmp/free-kb) 20% $2"
DF
chmod 755 "$root/bin/df"
echo 400000 > "$root/tmp/free-kb"
printf 'fixture\n' > "$root/etc/ssl/certs/ca-certificates.crt"
printf 'owner\n' > "$root/etc/config/uhttpd"
printf 'owner\n' > "$root/etc/config/firewall"
: > "$root/lib/functions/procd.sh"

# Simulate procfs in the chroot. Use short-lived real children for kill -0
# and TERM. No host daemon or host /proc is visible to these scripts.
: > "$root/proc/net/tcp"
: > "$root/proc/net/udp"
cat > "$root/bin/netstat" <<'NETSTAT'
#!/bin/sh
if [ -s /proc/net/tcp ]; then echo 'tcp 0 0 0.0.0.0:8095 0.0.0.0:* LISTEN'; fi
NETSTAT
cat > "$root/bin/fake-panel" <<'PANEL'
#!/bin/sh
file="$1"; shift
mkdir -p "/proc/$$" || exit 1
trap 'rm -f "/proc/$$/cmdline"; exit 0' TERM
printf '%s\0' "$@" > "/proc/$$/cmdline"
echo $$ > "$file"
while :; do sleep 1; done
PANEL
chmod 755 "$root/bin/netstat" "$root/bin/fake-panel"
# Record the procd arguments.
cat > "$root/etc/rc.common" <<'RC'
#!/bin/sh
extra_command() { :; }
procd_open_instance() { echo "instance $*" >> /tmp/params; }
procd_close_instance() { :; }
procd_set_param() {
  echo "$*" >> /tmp/params
  if [ "$1" = pidfile ]; then
    fsr_stop_pid "$2" panel || { echo "procd fixture: previous panel did not stop" >&2; exit 1; }
    fake-panel "$2" /usr/sbin/uhttpd -h /usr/share/fsr/www </dev/null >/dev/null 2>&1 &
  fi
}
. "$1"
case "$2" in
  enable|disable) echo "$2" >> /tmp/params ;;
  restart) start_service ;;
  stop) stop_service && fsr_stop_pid "$FSR_PID" panel ;;
  *) exit 1 ;;
esac
RC

cat > "$root/usr/sbin/nft" <<'NFT'
#!/bin/sh
[ "$*" = 'list tables' ]
NFT
cat > "$root/usr/bin/opkg" <<'OPKG'
#!/bin/sh
[ "$1" = print-architecture ] && { echo 'arch aarch64_generic 10'; exit 0; }
echo "$*" >> /tmp/unexpected
exit 1
OPKG
for binary in curl jq uhttpd iptables; do
  printf '#!/bin/sh\necho "$0" >> /tmp/unexpected\nexit 1\n' > "$root/usr/sbin/$binary"
done
chmod 755 "$root/usr/sbin/"* "$root/usr/bin/opkg" "$root/etc/rc.common"

run_image /bin/sh /src/install.sh --adopt --dry-run > "$root/tmp/plan" || {
  cat "$root/tmp/plan"
  run_image /bin/df -kP /overlay
  exit 1
}
for key in 'OpenWrt (opkg)' 'arch=arm64' 'RAM=256 МБ' 'свободно: 64 МБ' '/overlay:' \
           'standard (GOMEMLIMIT=16MiB)' D2K SmartDNS WARP 'Панель FSR'; do
  grep -Fq "$key" "$root/tmp/plan" || { cat "$root/tmp/plan"; exit 1; }
done
echo 20479 > "$root/tmp/free-kb"
for mode in --dry-run ''; do
  if run_image /bin/sh /src/install.sh --adopt $mode > "$root/tmp/rejected" 2>&1; then exit 1; fi
  grep -q '20 МБ' "$root/tmp/rejected"
  if [ "$mode" = --dry-run ]; then
    for key in D2K SmartDNS WARP 'Панель FSR'; do grep -Fq "$key" "$root/tmp/rejected"; done
  fi
done
[ ! -e "$root/tmp/fsr-run" ] && [ ! -e "$root/etc/fsr" ] && [ ! -e "$root/tmp/unexpected" ] || exit 1
echo 20480 > "$root/tmp/free-kb"
run_image /bin/sh /src/install.sh --dry-run --adopt >/dev/null
echo 400000 > "$root/tmp/free-kb"
echo 'PASS: OpenWrt 23.05 opkg, standard profile and 20 MiB preflight before writes'

# Exercise both clean OpenWrt paths in fresh PID and network namespaces.
# The panel, package manager and two local release archives are fixtures.
# Use real jq, BusyBox tar/sha256sum and the normal five-stage installer.
clean_stack() (
  image="$(mktemp -d)"
  trap 'rm -rf "$image"' 0
  cp -R "$root/." "$image/"
  printf '%s\n' "$1" > "$image/etc/openwrt_release"
  pkg="$2"
  shift 2
  if [ "$pkg" = apk ]; then
    mkdir -p "$image/usr/share/luci/menu.d" "$image/www/luci-static/resources/view"
    if [ "$#" != 0 ]; then
      echo foreign > "$image/tmp/foreign"
      ln -s /tmp/foreign "$image/www/luci-static/resources/view/fsr.js"
      echo foreign > "$image/usr/share/luci/menu.d/luci-app-fsr.json"
    fi
  fi
  cp -L "$(command -v jq)" "$image/usr/sbin/jq"
  ldd "$(command -v jq)" | awk '{for (i=1;i<=NF;i++) if ($i ~ /^\//) print $i}' |
    while IFS= read -r dep; do
      mkdir -p "$image$(dirname "$dep")"
      cp -L "$dep" "$image$dep"
    done
  cat > "$image/usr/bin/$pkg" <<'MANAGER'
#!/bin/sh
case "$*" in
  print-architecture) echo 'arch aarch64_generic 10' ;;
  --print-arch) echo aarch64_generic ;;
  'list-installed smartdns') exit 0 ;;
  'info -e smartdns') exit 1 ;;
  update|'add kmod-tun'|'install kmod-tun') [ -s /etc/fsr/backup/initial/fsr.conf ] ;;
  'install smartdns'|'add smartdns')
    echo "${0##*/}:smartdns" >> /tmp/steps
    cp /tmp/smartdns-fixture /usr/sbin/smartdns
    chmod 755 /usr/sbin/smartdns ;;
  *) echo "$*" >> /tmp/unexpected; exit 1 ;;
esac
MANAGER
  chmod 755 "$image/usr/bin/$pkg"
  # An isolated, short-lived process with the exact private command line
  # and matching socket inodes. There is no answering DNS server in this
  # namespace. The installed daemon path with a successful A reply is run
  # separately under BusyBox ash in lan-dns-integration.sh.
  cat > "$image/tmp/smartdns-fixture" <<'SMARTDNS'
#!/bin/sh
set -eu
[ "$*" = "-c /etc/fsr/smartdns.conf -p /tmp/fsr-run/smartdns.pid" ]
for proto in bind bind-tcp; do
  grep -Fxq "$proto 127.0.0.1:5354" "$2"
  grep -Fxq "$proto 192.0.2.1:5354@br-lan" "$2"
done
sleep 30 </dev/null >/dev/null 2>&1 &
pid=$!
mkdir -p "/proc/$pid/fd"
printf '%s\0' "$0" "$@" > "/proc/$pid/cmdline"
for n in 0 1 2 3; do ln -s "socket:[5354$n]" "/proc/$pid/fd/$((4+n))"; done
echo '0: 0100007F:14EA 00000000:0000 07 0:0 0:0 0 0 0 53540' > /proc/net/udp
echo '1: 010200C0:14EA 00000000:0000 07 0:0 0:0 0 0 0 53541' >> /proc/net/udp
echo '0: 0100007F:14EA 00000000:0000 0A 0:0 0:0 0 0 0 53542' > /proc/net/tcp
echo '1: 010200C0:14EA 00000000:0000 0A 0:0 0:0 0 0 0 53543' >> /proc/net/tcp
echo "$pid" > "$4"
SMARTDNS
  (
    cd "$image/tmp"
    mkdir scripts
    cat > scripts/install.sh <<'D2K'
#!/bin/sh
set -e
[ "$D2K_SOURCE" = local ] && [ "$D2K_RELEASE_ID" = d2k-test ] && [ -s "$D2K_LOCAL/scripts/install.sh" ] || exit 1
mkdir -p /opt/d2k
echo "$D2K_RELEASE_ID" > /opt/d2k/release-id
echo d2k >> /tmp/steps
D2K
    tar -czf d2k-arm64.tar.gz scripts/install.sh
    printf '{"release_id":"d2k-test","assets":{"arm64":{"sha256":"%s"}}}\n' \
      "$(sha256sum d2k-arm64.tar.gz | awk '{print $1}')" > latest.json
    cat > usque <<'USQUE'
#!/bin/sh
[ "$1" != version ] || { echo 'usque version: v5.0.0'; exit 0; }
[ "$1" = register ] || exit 1
echo warp >> /tmp/steps
echo '{}' > config.json
USQUE
    zip -q usque_test_linux_arm64.zip usque
    sha256sum usque_test_linux_arm64.zip > checksums.txt
  )
  cat > "$image/usr/sbin/curl" <<'DOWNLOAD'
#!/bin/sh
while [ "$#" -gt 0 ]; do
  case "$1" in
    https://*) url="$1" ;;
    -o) shift; out="$1" ;;
  esac
  shift
done
case "$url" in
  https://github.com/necronicle/d2k/releases/latest/download/latest.json|\
  https://github.com/necronicle/d2k/releases/download/d2k-test/d2k-arm64.tar.gz)
    echo fetch >> /tmp/d2k.calls ;;
  https://api.github.com/repos/Diniboy1123/usque/releases/latest)
    echo '{"assets":[{"name":"usque_test_linux_arm64.zip","browser_download_url":"https://fixture/usque_test_linux_arm64.zip"},{"name":"checksums.txt","browser_download_url":"https://fixture/checksums.txt"}]}'
    exit 0 ;;
  https://fixture/*) ;;
  *) echo unknown >> /tmp/unexpected; exit 1 ;;
esac
cp "/tmp/${url##*/}" "$out"
DOWNLOAD
  chmod 755 "$image/usr/sbin/curl"
  unshare --net --pid --fork sh -ec '
    ip link set lo up
    ip link add br-lan type dummy
    ip address add 192.0.2.1/24 dev br-lan
    ip link set br-lan up
    image=$1; shift
    exec env -i PATH=/usr/sbin:/usr/bin:/sbin:/bin chroot "$image" sh /src/install.sh "$@"
  ' sh "$image" "$@" > "$image/tmp/result" 2>&1 || { cat "$image/tmp/result"; exit 1; }
  [ -x "$image/usr/bin/fsr" ] && [ -x "$image/usr/share/fsr/bin/usque" ] &&
    [ -x "$image/usr/sbin/smartdns" ] && [ ! -e "$image/tmp/unexpected" ] || {
      cat "$image/tmp/result"
      if [ -e "$image/tmp/unexpected" ]; then cat "$image/tmp/unexpected"; fi
      exit 1
    }
  grep -qx 'MOD_SMARTDNS="1"' "$image/etc/fsr/fsr.conf" &&
    grep -qx 'SMARTDNS_MODE="local"' "$image/etc/fsr/fsr.conf" &&
    grep -Fq 'SmartDNS запущен, перехват DNS не подтверждён' "$image/tmp/result" &&
    grep -Fq 'SmartDNS: LAN DNS bypassed' "$image/tmp/fsr.log" &&
    [ -s "$image/tmp/fsr-run/dns.watch" ] && [ ! -e "$image/tmp/fsr-run/dns.active" ] &&
    [ ! -e "$image/tmp/fsr-run/dns.rules" ] && [ ! -e "$image/etc/fsr/dnsmasq.before-lan" ] || {
      cat "$image/tmp/result"
      grep 'SmartDNS\|smartdns-sync' "$image/tmp/fsr.log" || :
      ls -1 "$image/tmp/fsr-run" | grep '^dns\.' || :
      exit 1
    }
  if [ "$#" = 0 ]; then
    [ "$(cat "$image/tmp/steps")" = "$(printf 'd2k\n%s:smartdns\nwarp' "$pkg")" ] ||
      { cat "$image/tmp/result"; cat "$image/tmp/steps"; exit 1; }
    grep -qx 'MOD_D2K="1"' "$image/etc/fsr/fsr.conf"
  else
    [ ! -e "$image/tmp/d2k.calls" ] && [ ! -e "$image/opt/d2k" ] || exit 1
    grep -qx 'MOD_D2K="0"' "$image/etc/fsr/fsr.conf"
    [ "$(cat "$image/tmp/steps")" = "$(printf '%s:smartdns\nwarp' "$pkg")" ] || exit 1
  fi
  if [ "$pkg" = opkg ]; then
    [ ! -e "$image/usr/share/luci" ] && [ ! -e "$image/www" ] && [ ! -e "$image/usr/share/fsr/luci" ] || exit 1
  elif [ "$#" = 0 ]; then
    grep -Fq ':8095' "$image/www/luci-static/resources/view/fsr.js"
    cmp etc/luci/luci-app-fsr.json "$image/usr/share/luci/menu.d/luci-app-fsr.json"
    # Issue #16 (MR90X): normal install (without --adopt) interrupted after
    # .installed, presets/ and usque/ were created (before fsr.conf) must resume
    # cleanly and preserve the intact initial snapshot.
    cp "$image/etc/fsr/backup/initial/fsr.conf" "$image/tmp/initial.before"
    rm -rf "$image/etc/fsr/fsr.conf" "$image/tmp/fsr-run"
    : > "$image/proc/net/tcp"
    : > "$image/proc/net/udp"
    unshare --net --pid --fork sh -ec '
      ip link set lo up
      ip link add br-lan type dummy
      ip address add 192.0.2.1/24 dev br-lan
      ip link set br-lan up
      image=$1
      exec env -i PATH=/usr/sbin:/usr/bin:/sbin:/bin chroot "$image" sh /src/install.sh
    ' sh "$image" > "$image/tmp/resume.result" 2>&1 || { cat "$image/tmp/resume.result"; exit 1; }
    cmp "$image/tmp/initial.before" "$image/etc/fsr/backup/initial/fsr.conf"
    [ -s "$image/etc/fsr/fsr.conf" ] && [ -x "$image/usr/share/fsr/bin/usque" ] || exit 1
    echo "PASS: OpenWrt $pkg normal (non-adopt) resume after interrupted install (MR90X)"
  else
    grep -qx foreign "$image/tmp/foreign"
    grep -qx foreign "$image/usr/share/luci/menu.d/luci-app-fsr.json"
    [ -L "$image/www/luci-static/resources/view/fsr.js" ] && [ ! -e "$image/usr/share/fsr/luci.sha256" ] || exit 1
  fi
  echo "PASS: OpenWrt $pkg clean installation $*"
)
clean_stack 23.05 opkg
clean_stack 25.12 apk
clean_stack 25.12 apk --skip-d2k

if run_image /bin/sh /src/install.sh --takeover-usque --dry-run >/dev/null 2>&1; then exit 1; fi
# Refuse to adopt a same-named file or a non-FSR installation.
printf 'unrelated\n' > "$root/usr/bin/fsr"
if run_image /bin/sh /src/install.sh --adopt --dry-run >/dev/null 2>&1; then exit 1; fi
grep -qx unrelated "$root/usr/bin/fsr"
rm "$root/usr/bin/fsr"
# Table 199 already contains a route. Reserve the other nine using rules
# alone, and verify that the read-only inventory refuses to install.
for id in 198 197 196 195 194 193 192 191 190; do
  ip rule add from 192.0.2.77 priority "$id" lookup "$id"
done
if run_image /bin/sh /src/install.sh --adopt --dry-run > "$root/tmp/rejected" 2>&1; then exit 1; fi
grep -q '190–199' "$root/tmp/rejected"
for id in 198 197 196 195 194 193 192 191 190; do
  ip rule del from 192.0.2.77 priority "$id" lookup "$id"
done
busy_port() {
  printf '  0: 00000000:1F9F 00000000:0000 0A 00000000:00000000 00:00000000 00000000 0 0 1 1\n' > "$root/proc/net/tcp"
  if run_image /bin/sh /src/install.sh --adopt --dry-run > "$root/tmp/rejected" 2>&1; then exit 1; fi
  grep -q 'Порт панели 8095' "$root/tmp/rejected"
  : > "$root/proc/net/tcp"
  [ ! -e "$root/tmp/fsr-run" ] || exit 1
}
busy_port
run_image /bin/sh /src/install.sh --dry-run --adopt
[ ! -e "$root/etc/fsr" ] && [ ! -e "$root/usr/share/fsr" ] || exit 1
run_image /bin/sh -c 'ip route show table 199' | grep -F '203.0.113.0/24 dev br-lan'
if run_image /bin/sh -c 'FSR_BACKUP=/dev/null/blocked sh /src/install.sh --adopt' > "$root/tmp/rejected" 2>&1; then exit 1; fi
grep -q 'начальную резервную копию' "$root/tmp/rejected"
[ ! -e "$root/etc/fsr" ] && [ ! -e "$root/usr/share/fsr" ] && [ ! -e "$root/etc/init.d/fsr" ] || exit 1
echo 'PASS: dry-run rejects occupied rules and port, first backup failure aborts installation'
mkdir "$root/etc/fsr"
# A listener bound specifically to another local address still owns the port.
printf '0: 00000000000000000000000001000000:14EA 00000000000000000000000000000000:0000 0A 0:0 0:0 0 0 0 9732\n' > "$root/proc/net/tcp6"
run_image /bin/sh /src/install.sh --adopt --dry-run | grep -Fq '5354 занят'
: > "$root/proc/net/tcp6"
# A non-FSR listener, even on a wildcard bind, makes this an external setup.
printf '0: 00000000:14EA 00000000:0000 07 0:0 0:0 0 0 0 9731\n' > "$root/proc/net/udp"
run_image /bin/sh /src/install.sh --adopt --dry-run | grep -Fq '5354 занят'
# Only a complete LuCI installation gets a menu. Inventory must be read-only.
menu="$root/usr/share/luci/menu.d/luci-app-fsr.json"
view="$root/www/luci-static/resources/view/fsr.js"
mkdir -p "${menu%/*}" "${view%/*}"
touch "$root/tmp/luci-indexcache" "$root/tmp/luci-indexcache.1" "$root/tmp/luci-other"
run_image /bin/sh /src/install.sh --adopt --dry-run >/dev/null
[ ! -e "$menu" ] && [ ! -e "$view" ] && [ -f "$root/tmp/luci-indexcache" ] || exit 1
[ ! -e "$root/etc/fsr/backup" ] || exit 1
run_image /bin/sh -c 'umask 077; sh /src/install.sh --adopt'
web="$root/usr/share/fsr/www"
for file in index.html i18n.js assets.js manifest.json favicon.svg; do
  [ "$(stat -c %a "$web/$file")" = 644 ]
done
for entry in "$web" "$web/cgi-bin" "$web/cgi-bin/api.cgi"; do
  [ "$(stat -c %a "$entry")" = 755 ]
done
[ "$(stat -c %a "$root/etc/fsr/fsr.conf")" = 600 ]
[ "$(stat -c %a "$root/etc/fsr/backup/initial")" = 700 ]
echo 'PASS: restrictive umask exposes only panel assets, keeping settings and checkpoints private'
jq -e '.["admin/services/fsr"] | .title=="FSR" and .action=={"type":"view","path":"fsr"}' "$menu" >/dev/null
sed 's/__FSR_PORT__/8095/g' etc/luci/fsr.js | cmp - "$view"
[ ! -e "$root/tmp/luci-indexcache" ] && [ ! -e "$root/tmp/luci-indexcache.1" ] && [ -f "$root/tmp/luci-other" ] || exit 1
grep -qx 'SMARTDNS_MODE="external"' "$root/etc/fsr/fsr.conf"
grep -qx 'MOD_SMARTDNS="0"' "$root/etc/fsr/fsr.conf"
grep -q '9731' "$root/proc/net/udp"
: > "$root/proc/net/udp"
echo 'PASS: interrupted before backup directory, external port 5354 left alone'
[ -s "$root/etc/fsr/backup/initial/fsr.conf" ]
echo 'Checking procd parameters and installed settings'
grep -q 'command /usr/sbin/uhttpd .* -p 192.0.2.1:8095 -p 127.0.0.1:8095 -h /usr/share/fsr/www .* -x /cgi-bin' "$root/tmp/params" ||
  { echo 'bad panel command' >&2; exit 1; }
for expected in 'LAN_IFACE="br-lan"' 'ROUTE_TABLE="198"' 'OPERA_ENABLED="0"' 'MOD_D2K="0"'; do
  grep -q "^$expected" "$root/etc/fsr/fsr.conf" || { echo "missing $expected" >&2; exit 1; }
done
echo 'Checking optional binaries, CGI permissions and static assets'
[ ! -e "$root/usr/bin/opera-proxy" ] && [ ! -e "$root/usr/share/fsr/bin/usque" ] || exit 1
[ -x "$root/usr/share/fsr/www/cgi-bin/api.cgi" ]
[ -x "$root/usr/share/fsr/scripts/updater.sh" ]
for helper in dns-lan.sh dnsmasq.sh smartdns-sync.sh; do
  [ -x "$root/usr/share/fsr/scripts/$helper" ]
  cmp "scripts/$helper" "$root/usr/share/fsr/scripts/$helper"
done
cmp scripts/d2k-report.sh "$root/usr/share/fsr/scripts/d2k-report.sh"
[ -x "$root/usr/share/fsr/scripts/warp-probe.sh" ]
[ -x "$root/usr/share/fsr/scripts/warp-country.sh" ]
cmp www/i18n.js "$root/usr/share/fsr/www/i18n.js"
printf 'owner\n' > "$root/usr/bin/opera-proxy"
[ -f "$root/etc/fsr/presets/geo_exit.list" ]
echo store.supercell.com > "$root/etc/fsr/presets/geo_exit.list"
printf '192.0.2.78\n' > "$root/etc/fsr/presets/custom.list"
run_image /bin/sh -ec 'FSR_LIB=/usr/share/fsr/scripts/lib.sh; . "$FSR_LIB"; fsr_set_conf FSR_PORT 9087'
touch "$root/tmp/luci-indexcache.port"
run_image /bin/sh /src/install.sh
sed 's/__FSR_PORT__/9087/g' etc/luci/fsr.js | cmp - "$view"
[ ! -e "$root/tmp/luci-indexcache.port" ] || exit 1
grep -q '192.0.2.78' "$root/etc/fsr/presets/custom.list"
grep -qx store.supercell.com "$root/etc/fsr/presets/geo_exit.list"
# A panel update passes --adopt even on a managed installation. Do not change ownership.
mkdir -p "$root/tmp/fsr-run/update.lock"
rm "$root/etc/fsr/adopt"
cp "$root/etc/fsr/fsr.conf" "$root/tmp/before"
run_image /bin/sh -c 'FSR_SELF_UPDATE=1 sh /src/install.sh --adopt'
cmp "$root/tmp/before" "$root/etc/fsr/fsr.conf"
[ ! -e "$root/etc/fsr/adopt" ]
rmdir "$root/tmp/fsr-run/update.lock"
# An upgrade from a panel with no LuCI helper creates two external files.
# Force its recovery branch. Never source the failed tree while cleaning it.
run_image /bin/sh -ec '
  FSR_LIB=/usr/share/fsr/scripts/lib.sh
  . "$FSR_LIB"
  fsr_load_conf
  . "$FSR_SCRIPTS/updater.sh"
  . "$FSR_SCRIPTS/luci.sh"
  fsr_luci_remove
  rm "$FSR_SHARE/luci.sha256" "$FSR_SCRIPTS/luci.sh"
  UPD_PREV="$FSR_RUN/prev-fsr"
  fsr_update_lock
  fsr_update_save_panel
  FSR_SELF_UPDATE=1 sh /src/install.sh --adopt
  fsr_luci_owned "$FSR_LUCI_MENU"
  fsr_luci_owned "$FSR_LUCI_VIEW"
  echo "touch /tmp/unexpected" > "$FSR_SCRIPTS/luci.sh"
  touch /tmp/luci-indexcache.failed
  fsr_update_panel_status() { echo "$1" > /tmp/recovery; }
  fsr_update_panel_ready() { sleep 1; fsr_pid_running "$FSR_PID" panel; }
  UPD_TAG=v9.0.0
  if (fsr_update_recover_panel http_failed); then exit 1; fi
  grep -qx rolled_back /tmp/recovery
  test ! -e "$FSR_SCRIPTS/luci.sh"
  test ! -e "$FSR_LUCI_MENU"
  test ! -e "$FSR_LUCI_VIEW"
  test ! -e /tmp/luci-indexcache.failed
  test ! -e /tmp/unexpected
  UPD_WORK="" UPD_SWAP="" UPD_DISCARD_PREV=1
  fsr_update_cleanup
  test ! -e "$UPD_PREV"
  test ! -e "$FSR_RUN/update.lock"
  # Retry through the same managed install path. The recovered service must
  # accept TERM and its replacement must have a fresh, verified PID.
  previous="$(cat "$FSR_PID")"
  fsr_update_lock
  # Pre-LuCI updater (v0.7.1) rolls back only the program tree. It must
  # never publish external files while its health check can still fail.
  mkdir -p "$UPD_PREV/share/scripts"
  echo "# legacy updater" > "$UPD_PREV/share/scripts/updater.sh"
  FSR_SELF_UPDATE=1 sh /src/install.sh --adopt
  test -d "$FSR_SHARE/luci/pending"
  test ! -e "$FSR_LUCI_MENU"
  test ! -e "$FSR_LUCI_VIEW"
  rm -rf "$UPD_PREV"
  fsr_update_unlock
  fsr_begin_operation
  fsr_luci_sync "$FSR_PORT"
  rmdir "$FSR_SHARE/luci/pending"
  fsr_luci_owned "$FSR_LUCI_MENU"
  fsr_luci_owned "$FSR_LUCI_VIEW"
  fsr_update_unlock
  fsr_pid_running "$FSR_PID" panel
  test "$(cat "$FSR_PID")" != "$previous"
  test ! -e "$FSR_RUN/update.lock"
'
cmp "$root/tmp/before" "$root/etc/fsr/fsr.conf"
[ ! -e "$root/etc/fsr/adopt" ]
cmp etc/luci/luci-app-fsr.json "$menu"
sed 's/__FSR_PORT__/9087/g' etc/luci/fsr.js | cmp - "$view"
echo 'PASS: emergency rollback to a pre-LuCI snapshot removes both assets and allows a clean retry'
# A port-only refresh and a failed application upgrade must leave the
# last good LuCI target in place, including the ownership receipt.
run_image /bin/sh -ec '
  FSR_LIB=/usr/share/fsr/scripts/lib.sh
  . "$FSR_LIB"
  fsr_load_conf
  . "$FSR_SCRIPTS/luci.sh"
  . "$FSR_SCRIPTS/updater.sh"
  UPD_PREV="$FSR_RUN/prev-fsr"
  fsr_update_save_panel
  fsr_luci_sync 9567
  grep -Fq ":9567" "$FSR_LUCI_VIEW"
  fsr_update_restore_panel
  fsr_luci_owned "$FSR_LUCI_VIEW"
  fsr_luci_owned "$FSR_LUCI_MENU"
'
grep -Fq ':9087' "$view"
touch "$root/tmp/luci-indexcache.remove"
mv "$root/usr/share/fsr/.installed" "$root/tmp/installed"
printf 'unknown\n' > "$root/usr/share/fsr/.installed"
if run_image /bin/sh /usr/share/fsr/uninstall.sh >/dev/null 2>&1; then exit 1; fi
mv "$root/tmp/installed" "$root/usr/share/fsr/.installed"
# A failed DNS cleanup must preserve all recovery data for another attempt.
mkdir -p "$root/tmp/fsr-run"
printf 'openwrt br-lan 192.0.2.1 5354 fsr-dns-123456\n' > "$root/tmp/fsr-run/dns.rules"
echo 'comment "fsr-dns-123456"' > "$root/tmp/lan-dns"
cp "$root/usr/sbin/nft" "$root/tmp/nft-default"
cat > "$root/usr/sbin/nft" <<'NFT'
#!/bin/sh
case "$*" in
  'list tables') if [ -e /tmp/lan-dns ]; then echo 'table inet fsr_dns'; fi ;;
  '-n list table inet fsr_dns') cat /tmp/lan-dns ;;
  'delete table inet fsr_dns') [ -f /tmp/ok-dns ] && rm /tmp/lan-dns ;;
  *) exit 1 ;;
esac
NFT
if run_image /bin/sh /usr/share/fsr/uninstall.sh >/dev/null 2>&1; then exit 1; fi
[ -s "$root/tmp/fsr-run/dns.rules" ] && [ -x "$root/usr/share/fsr/scripts/smartdns-sync.sh" ] || exit 1
touch "$root/tmp/ok-dns"
echo private > "$root/tmp/fsr-smartdns.log"
echo rotated > "$root/tmp/fsr-smartdns.log.1"
echo foreign > "$root/tmp/other-smartdns.log"
run_image /bin/sh /usr/share/fsr/uninstall.sh
[ ! -e "$root/tmp/fsr-smartdns.log" ] && [ ! -e "$root/tmp/fsr-smartdns.log.1" ] || exit 1
grep -qx foreign "$root/tmp/other-smartdns.log"
[ ! -e "$root/tmp/lan-dns" ] && [ ! -e "$root/tmp/fsr-run/dns.rules" ] || exit 1
mv "$root/tmp/nft-default" "$root/usr/sbin/nft"
echo 'PASS: OpenWrt uninstall retains the DNS manager on failure and removes its own table on retry'
[ ! -e "$menu" ] && [ ! -e "$view" ] && [ ! -e "$root/tmp/luci-indexcache.remove" ] || exit 1
[ -f "$root/tmp/luci-other" ] || exit 1
rmdir "${menu%/*}" "${view%/*}"
echo 'PASS: LuCI menu, configured port, cache invalidation, program rollback and uninstall'
[ ! -e "$root/etc/fsr" ] && [ ! -e "$root/usr/share/fsr" ] && [ ! -e "$root/etc/init.d/fsr" ] || exit 1
grep -q '^disable' "$root/tmp/params"
for foreign in etc/config/uhttpd etc/config/firewall usr/bin/opera-proxy; do
  grep -qx owner "$root/$foreign"
done
if [ -e "$root/tmp/unexpected" ]; then cat "$root/tmp/unexpected"; exit 1; fi
echo 'PASS: offline OpenWrt install, procd arguments, adoption, upgrade and uninstall'

# With both managers visible, 25.12 must use apk only. A missing CA bundle
# is installed once, after the first checkpoint, never during --dry-run.
echo '25.12' > "$root/etc/openwrt_release"
mv "$root/etc/ssl/certs/ca-certificates.crt" "$root/tmp/bundle"
cat > "$root/usr/bin/apk" <<'APK'
#!/bin/sh
case "$*" in
  --print-arch) echo aarch64_generic; exit 0 ;;
  update|'add ca-bundle') [ -s /etc/fsr/backup/initial/fsr.conf ] || exit 1 ;;
  *) echo "unexpected apk: $*" >> /tmp/unexpected; exit 1 ;;
esac
echo "$*" >> /tmp/apk.calls
if [ "$1" = add ]; then cp /tmp/bundle /etc/ssl/certs/ca-certificates.crt; fi
APK
printf '#!/bin/sh\necho unexpected >> /tmp/unexpected\nexit 1\n' > "$root/etc/init.d/d2k"
chmod 755 "$root/usr/bin/apk" "$root/etc/init.d/d2k"
mkdir -p "$root/opt/d2k"
printf 'MODE=apply\n' > "$root/opt/d2k/config"
run_image /bin/sh /src/install.sh --adopt --dry-run > "$root/tmp/apk-plan"
grep -Fq '(apk): ca-bundle' "$root/tmp/apk-plan"
grep -Fq 'OpenWrt (apk)' "$root/tmp/apk-plan"
grep -q 'D2K .*подхватить' "$root/tmp/apk-plan"
[ ! -e "$root/tmp/apk.calls" ] && [ ! -e "$root/etc/fsr" ] || exit 1
# Empty first-install directories are resumable, never a valid snapshot.
mkdir "$root/etc/fsr"
run_image /bin/sh /src/install.sh --adopt --dry-run >/dev/null
[ ! -e "$root/etc/fsr/backup" ] || exit 1
ln -s /tmp/foreign "$root/etc/fsr/backup"
if run_image /bin/sh /src/install.sh --adopt >/dev/null 2>&1; then exit 1; fi
[ -L "$root/etc/fsr/backup" ] || exit 1
rm "$root/etc/fsr/backup"
mkdir "$root/etc/fsr/backup"
for path in .foreign backup/.unfinished backup/previous; do
  printf 'keep\n' > "$root/etc/fsr/$path"
  if run_image /bin/sh /src/install.sh --adopt >/dev/null 2>&1; then exit 1; fi
  grep -qx keep "$root/etc/fsr/$path"
  rm "$root/etc/fsr/$path"
done
mkdir "$root/etc/fsr/backup/initial"
if run_image /bin/sh /src/install.sh --adopt >/dev/null 2>&1; then exit 1; fi
rmdir "$root/etc/fsr/backup/initial"
[ ! -e "$root/tmp/apk.calls" ] || exit 1
echo 'PASS: empty first-install paths accepted, foreign, hidden, linked and incomplete backups preserved'
# Issue #16: an interrupted first install after creating backup/initial must
# resume safely while keeping the intact initial snapshot, yet still reject
# foreign files or a corrupted initial snapshot.
: > "$root/tmp/apk.fail-once"
cat > "$root/usr/bin/apk" <<'APK'
#!/bin/sh
case "$*" in
  --print-arch) echo aarch64_generic; exit 0 ;;
  update|'add ca-bundle') [ -s /etc/fsr/backup/initial/fsr.conf ] || exit 1 ;;
  *) echo "unexpected apk: $*" >> /tmp/unexpected; exit 1 ;;
esac
echo "$*" >> /tmp/apk.calls
if [ "$1" = add ] && [ -e /tmp/apk.fail-once ]; then rm -f /tmp/apk.fail-once; exit 1; fi
if [ "$1" = add ]; then cp /tmp/bundle /etc/ssl/certs/ca-certificates.crt; fi
APK
chmod 755 "$root/usr/bin/apk"
if run_image /bin/sh /src/install.sh --adopt >/dev/null 2>&1; then exit 1; fi
[ -s "$root/etc/fsr/backup/initial/fsr.conf" ] && [ ! -e "$root/etc/fsr/fsr.conf" ] && [ ! -e "$root/usr/share/fsr/.installed" ] || exit 1
cp "$root/etc/fsr/backup/initial/fsr.conf" "$root/tmp/initial.saved"
# Foreign file inside /etc/fsr must still block resumption and explain why.
printf 'foreign\n' > "$root/etc/fsr/foreign"
if run_image /bin/sh /src/install.sh --adopt >"$root/tmp/foreign.out" 2>&1; then exit 1; fi
grep -Fq 'посторонний элемент: /etc/fsr/foreign' "$root/tmp/foreign.out"
rm "$root/etc/fsr/foreign" "$root/tmp/foreign.out"
# Corrupted initial snapshot must also block resumption.
mv "$root/etc/fsr/backup/initial/fsr.conf" "$root/tmp/initial.orig"
: > "$root/etc/fsr/backup/initial/fsr.conf"
if run_image /bin/sh /src/install.sh --adopt >/dev/null 2>&1; then exit 1; fi
mv "$root/tmp/initial.orig" "$root/etc/fsr/backup/initial/fsr.conf"
# Issue #16 (MR90X): interrupted install AFTER creating .installed, presets/
# and usque/ (before fsr.conf was written) must resume safely, preserve initial
# snapshot, and still reject foreign files inside /etc/fsr.
mkdir -p "$root/usr/share/fsr" "$root/etc/fsr/presets" "$root/etc/fsr/usque"
printf 'FSR OpenWrt\n' > "$root/usr/share/fsr/.installed"
printf 'foreign\n' > "$root/etc/fsr/unexpected-file"
refuse_incomplete() {
  if run_image /bin/sh /src/install.sh --adopt --dry-run > "$root/tmp/plan-refusal" 2>&1; then exit 1; fi
  if run_image /bin/sh /src/install.sh --adopt > "$root/tmp/install-refusal" 2>&1; then exit 1; fi
  grep -F "$1" "$root/tmp/plan-refusal" > "$root/tmp/reason"
  grep -F "$1" "$root/tmp/install-refusal" | cmp - "$root/tmp/reason"
  [ ! -e "$root/etc/fsr/fsr.conf" ]
  grep -qx 'FSR OpenWrt' "$root/usr/share/fsr/.installed"
}
refuse_incomplete 'посторонний элемент: /etc/fsr/unexpected-file'
grep -qx foreign "$root/etc/fsr/unexpected-file"
rm "$root/etc/fsr/unexpected-file"
mv "$root/etc/fsr/backup/initial/fsr.conf" "$root/tmp/initial.orig"
: > "$root/etc/fsr/backup/initial/fsr.conf"
refuse_incomplete 'неполная или повреждённая копия: /etc/fsr/backup/initial'
[ -f "$root/etc/fsr/backup/initial/fsr.conf" ] && [ ! -s "$root/etc/fsr/backup/initial/fsr.conf" ] || exit 1
mv "$root/tmp/initial.orig" "$root/etc/fsr/backup/initial/fsr.conf"
echo 'PASS: dry-run and install reject the same owned leftovers with the same reason'
# Intact initial snapshot + owned incomplete dirs allows clean resumption.
touch "$root/tmp/luci-indexcache.untouched"
run_image /bin/sh /src/install.sh --adopt
cmp "$root/tmp/initial.saved" "$root/etc/fsr/backup/initial/fsr.conf"
grep -qx 'MOD_D2K="1"' "$root/etc/fsr/fsr.conf"
run_image /bin/sh /src/install.sh --adopt
[ "$(cat "$root/tmp/apk.calls")" = "$(printf 'update\nadd ca-bundle\nupdate\nadd ca-bundle')" ]
ln -s /tmp/other-smartdns.log "$root/tmp/fsr-smartdns.log"
ln -s /tmp/no-such-log "$root/tmp/fsr-smartdns.log.1"
run_image /bin/sh /usr/share/fsr/uninstall.sh
[ -L "$root/tmp/fsr-smartdns.log" ] && [ -L "$root/tmp/fsr-smartdns.log.1" ] || exit 1
grep -qx foreign "$root/tmp/other-smartdns.log"
rm "$root/tmp/fsr-smartdns.log" "$root/tmp/fsr-smartdns.log.1"
[ ! -e "$root/tmp/unexpected" ] && [ -x "$root/etc/init.d/d2k" ] || exit 1
[ ! -e "${menu%/*}" ] && [ ! -e "${view%/*}" ] && [ -f "$root/tmp/luci-indexcache.untouched" ] || exit 1
echo 'PASS: OpenWrt apk without LuCI leaves both directories and cache untouched'
grep -qx 'MODE=apply' "$root/opt/d2k/config"
rm "$root/etc/init.d/d2k" "$root/opt/d2k/config" "$root/usr/bin/apk"
rmdir "$root/opt/d2k"
echo 'PASS: OpenWrt apk respects inventory, dry run, backup and existing D2K'

# Reuse the same BusyBox image with Entware instead. No network or real daemons.
rm -f "$root/usr/sbin/iptables" "$root/etc/openwrt_release" "$root/usr/sbin/curl" "$root/usr/sbin/jq"
mkdir -p "${menu%/*}" "${view%/*}"
printf '#!/bin/sh\necho "$*" >> /tmp/iptables-calls\nexit 1\n' > "$root/usr/sbin/iptables"
chmod 755 "$root/usr/sbin/iptables"
mkdir -p "$root/opt/etc/init.d" "$root/opt/sbin" "$root/opt/bin" "$root/opt/etc/ndm/netfilter.d"
cat > "$root/opt/bin/opkg" <<'OPKG'
#!/bin/sh
case "$1" in
  print-architecture) echo "arch $(cat /tmp/cpu) 10" ;;
  list-installed) for p in lighttpd lighttpd-mod-cgi jq curl ca-bundle; do echo "$p - 1"; done ;;
  status) exit 0 ;;
  update) echo "$*" >> /tmp/smart.calls ;;
  install)
    [ "$2" = smartdns ] || exit 1
    echo "$*" >> /tmp/smart.calls
    printf '#!/bin/sh\nexit 1\n' > /opt/sbin/smartdns
    chmod 755 /opt/sbin/smartdns ;;
  *) echo "unexpected opkg: $*" >> /tmp/unexpected; exit 1 ;;
esac
OPKG
cat > "$root/opt/sbin/lighttpd" <<'LIGHTTPD'
#!/bin/sh
[ "$1" = -f ] && [ "$2" = /opt/etc/fsr/lighttpd.conf ] || exit 1
fake-panel /opt/var/run/fsr-lighttpd.pid "$0" "$@" </dev/null >/dev/null 2>&1 &
LIGHTTPD
chmod 755 "$root/opt/bin/opkg" "$root/opt/sbin/lighttpd"
for row in 'aarch64_generic arm64 arm64 512 full 24' 'arm_cortex-a7 armv7 arm 256 standard 16' \
           'mips_24kc mips mips 128 lite 12' 'mipsel_24kc mipsle mipsel 128 lite 12'; do
  set -- $row
  echo "$1" > "$root/tmp/cpu"
  memory "$4"
  run_image /bin/sh /src/install.sh --dry-run > "$root/tmp/plan"
  for key in "Keenetic / Entware (opkg)" "arch=$2" "RAM=$4 МБ" "/opt:" \
             "$5 (GOMEMLIMIT=${6}MiB)" "d2k-$3.tar.gz" SmartDNS WARP 'Панель FSR'; do
    grep -Fq "$key" "$root/tmp/plan" || { cat "$root/tmp/plan"; exit 1; }
  done
done
echo x86_64 > "$root/tmp/cpu"
run_image /bin/sh /src/install.sh --dry-run > "$root/tmp/plan"
grep -Fq 'нет сборки для amd64' "$root/tmp/plan"
grep -Fq 'Панель FSR' "$root/tmp/plan"
echo mipsel_24kc > "$root/tmp/cpu"
run_image /bin/sh /src/install.sh --dry-run --skip-d2k > "$root/tmp/plan"
grep -Fq 'пропустить (--skip-d2k)' "$root/tmp/plan"
[ ! -e "$root/tmp/smart.calls" ] && [ ! -e "$root/opt/d2k" ] && [ ! -e "$root/tmp/unexpected" ] || exit 1
echo 'PASS: Entware inventory, full/standard/lite, all D2K assets and --skip-d2k'
busy_port
[ ! -e "$root/opt/etc/fsr" ] && [ ! -e "$root/opt/share/fsr" ] || exit 1
run_image /bin/sh /src/install.sh --adopt --dry-run > "$root/tmp/udp-plan"
grep -Fq 'opkg install netcat' "$root/tmp/udp-plan"
grep -Fq 'opkg install socat' "$root/tmp/udp-plan"
printf '#!/bin/sh\nexit 0\n' > "$root/opt/bin/socat"
chmod 755 "$root/opt/bin/socat"
run_image /bin/sh /src/install.sh --adopt --dry-run > "$root/tmp/udp-plan"
if grep -q 'opkg install netcat' "$root/tmp/udp-plan"; then exit 1; fi
rm "$root/opt/bin/socat"
run_image /bin/sh /src/install.sh --adopt
[ -x "$root/opt/etc/init.d/S96fsr" ] && [ -x "$root/opt/bin/fsr" ] || exit 1
grep -q '^LAN_IFACE="br0"' "$root/opt/etc/fsr/fsr.conf"
cmp www/i18n.js "$root/opt/share/fsr/www/i18n.js"
[ -x "$root/opt/share/fsr/scripts/updater.sh" ]
[ -x "$root/opt/share/fsr/scripts/warp-probe.sh" ]
[ -x "$root/opt/share/fsr/scripts/warp-country.sh" ]
[ ! -e "$root/opt/sbin/opera-proxy" ]
mkdir -p "$root/tmp/fsr-run/update.lock"
cp "$root/opt/etc/fsr/fsr.conf" "$root/tmp/before"
run_image /bin/sh -c 'FSR_SELF_UPDATE=1 sh /src/install.sh --adopt'
cmp "$root/tmp/before" "$root/opt/etc/fsr/fsr.conf"
rmdir "$root/tmp/fsr-run/update.lock"
[ ! -e "$root/opt/etc/fsr/usque.owned" ]
# An external tunnel is read-only, including on a regular reinstall and
# when the user supplies --with-usque. Even a version query is observable.
mkdir -p "$root/opt/etc/usque"
echo '{"owner":"external"}' > "$root/opt/etc/usque/config.json"
printf '#!/bin/sh\necho "$0 $*" >> /tmp/unexpected\nexit 1\n' > "$root/tmp/foreign"
chmod 755 "$root/tmp/foreign"
cp "$root/tmp/foreign" "$root/opt/etc/init.d/S97usque"
cp "$root/tmp/foreign" "$root/opt/sbin/usque"
run_image /bin/sh /src/install.sh
[ ! -e "$root/opt/etc/fsr/usque.owned" ]
# A failed stop or cleanup must leave the manager and all hooks in place.
failed_removal() {
  control="$root/$1"
  mv "$control" "$root/tmp/control"
  printf '#!/bin/sh\n# Managed by FSR\necho attempted > /tmp/failed-stop\nexit 1\n' > "$control"
  chmod 755 "$control"
  if run_image /bin/sh /opt/share/fsr/uninstall.sh --with-usque >/dev/null 2>&1; then exit 1; fi
  grep -qx attempted "$root/tmp/failed-stop"
  rm "$root/tmp/failed-stop"
  for path in etc/init.d/S96fsr etc/init.d/S97usque etc/ndm/netfilter.d/114-fsr-fw.sh \
      sbin/usque bin/fsr share/fsr/scripts/routes-sync.sh share/fsr/uninstall.sh; do
    [ -x "$root/opt/$path" ] || exit 1
  done
  mv "$root/tmp/control" "$control"
}
failed_removal opt/share/fsr/scripts/smartdns-sync.sh
failed_removal opt/etc/init.d/S96fsr
failed_removal opt/share/fsr/scripts/routes-sync.sh
run_image /bin/sh /opt/share/fsr/uninstall.sh --with-usque
[ ! -e "$menu" ] && [ ! -e "$view" ] && [ -f "$root/tmp/luci-indexcache.untouched" ] || exit 1
echo 'PASS: Entware ignores LuCI paths'
cmp "$root/tmp/foreign" "$root/opt/etc/init.d/S97usque"
cmp "$root/tmp/foreign" "$root/opt/sbin/usque"
grep -qx '{"owner":"external"}' "$root/opt/etc/usque/config.json"
[ ! -e "$root/tmp/unexpected" ]
echo 'PASS: external usque preserved, failed service stop and route cleanup keep all controls'
rm "$root/opt/etc/init.d/S97usque" "$root/opt/sbin/usque" "$root/opt/etc/usque/config.json"
# Feed the ARM install_usque path an offline upstream ZIP and its SHA-256 manifest.
echo arm_cortex-a7 > "$root/tmp/cpu"
printf '#!/bin/sh\necho "usque version: v2.0.0"\n' > "$root/tmp/usque"
(cd "$root/tmp" && zip -q usque_2.0.0_linux_armv7.zip usque && sha256sum usque_2.0.0_linux_armv7.zip > checksums.txt)
cat > "$root/opt/bin/curl" <<'CURL'
#!/bin/sh
case "$*" in
  *"--proto =https --proto-redir =https"*) ;;
  *) echo 'unrestricted curl' >> /tmp/unexpected; exit 1 ;;
esac
case "$*" in
  *necronicle/d2k/*) echo "$*" >> /tmp/gate.fetch; exit 7 ;;
  *https://api.github.com/*) echo '{}' ;;
  *https://fixture/*)
    url="" out=""
    while [ "$#" -gt 0 ]; do
      case "$1" in
        https://fixture/*) url="$1" ;;
        -o) shift; out="$1" ;;
      esac
      shift
    done
    [ -n "$url" ] && [ -n "$out" ] || exit 1
    cp "/tmp/${url##*/}" "$out" ;;
  *) exit 1 ;;
esac
CURL
cat > "$root/opt/bin/jq" <<'JQ'
#!/bin/sh
case "$*" in
  *tag_name*) echo v2.0.0 ;;
  *checksums.txt*) echo https://fixture/checksums.txt ;;
  *browser_download_url*) echo https://fixture/usque_2.0.0_linux_armv7.zip ;;
  *endswith*) echo usque_2.0.0_linux_armv7.zip ;;
esac
JQ
chmod 755 "$root/opt/bin/curl" "$root/opt/bin/jq"
run_image /bin/sh /src/install.sh > "$root/tmp/soft" 2>&1 || { cat "$root/tmp/soft"; exit 1; }
grep -q 'latest.json' "$root/tmp/gate.fetch"
grep -q 'D2K не установлен' "$root/tmp/soft"
grep -qx 'install smartdns' "$root/tmp/smart.calls"
# This package deliberately exits at launch. Do not persist a failed
# resolver as active, or an unrelated later rollback will restart it.
grep -Fq 'SmartDNS установлен, но запуск не подтверждён' "$root/tmp/soft"
grep -qx 'MOD_SMARTDNS="0"' "$root/opt/etc/fsr/fsr.conf"
grep -q '^SMARTDNS_MODE="standby"' "$root/opt/etc/fsr/fsr.conf"
grep -qx 'MOD_D2K="0"' "$root/opt/etc/fsr/fsr.conf"
grep -qx 'PROFILE="lite"' "$root/opt/etc/fsr/fsr.conf"
[ -x "$root/opt/bin/fsr" ] && [ ! -e "$root/opt/d2k" ] || exit 1
echo 'PASS: D2K network failure still installs SmartDNS, verified WARP and the FSR panel'
grep -qx 'Managed by FSR' "$root/opt/etc/fsr/usque.owned"
cmp "$root/tmp/usque" "$root/opt/sbin/usque"
failed_removal opt/etc/init.d/S97usque
# Simulate a still-running managed tunnel after its PID file disappeared.
mkdir "$root/proc/54321"
echo usque > "$root/proc/54321/comm"
printf '%s\0' /opt/sbin/usque -c /opt/etc/usque/config.json nativetun \
  --on-connect /opt/etc/usque/on-connect.sh > "$root/proc/54321/cmdline"
[ ! -e "$root/opt/var/run/usque.pid" ]
if run_image /bin/sh /opt/share/fsr/uninstall.sh --with-usque > "$root/tmp/rejected" 2>&1; then exit 1; fi
grep -q 'Процессы FSR ещё работают' "$root/tmp/rejected"
[ -x "$root/opt/etc/init.d/S97usque" ] && [ -x "$root/opt/sbin/usque" ] || exit 1
rm "$root/proc/54321/comm" "$root/proc/54321/cmdline"
echo 'PASS: missing PID file does not orphan a live FSR tunnel'
[ -x "$root/opt/etc/usque/on-connect.sh" ] && [ -x "$root/opt/etc/usque/on-disconnect.sh" ] || exit 1
# Self-updating from 0.3.1 passes --adopt and holds the old lock.
mkdir -p "$root/tmp/fsr-run/updater.lock"
run_image /bin/sh -c 'FSR_SELF_UPDATE=1 sh /src/install.sh --adopt'
rmdir "$root/tmp/fsr-run/updater.lock"
grep -qx 'Managed by FSR' "$root/opt/etc/fsr/usque.owned"
run_image /bin/sh /src/install.sh --adopt
[ ! -e "$root/opt/etc/fsr/usque.owned" ]
echo 'PASS: Entware HTTPS installer, usque ownership, legacy handover and explicit adoption'

# Entware-only explicit transfer. Preserve the external profile and replace
# neither the binary nor the previous init script before a valid snapshot.
s97="$root/opt/etc/init.d/S97usque"
cfg="$root/opt/etc/fsr/fsr.conf"
usq="$root/opt/etc/usque"
usqpid="$root/opt/var/run/usque.pid"
cp "$root/tmp/foreign" "$s97"
cp "$root/tmp/foreign" "$usq/on-connect.sh"
echo '{"owner":"original"}' > "$usq/config.json"
cp "$cfg" "$root/tmp/before-takeover"
cat > "$root/opt/sbin/usque" <<'FAKE'
#!/bin/sh
[ "$1" = -c ] && [ "$3" = nativetun ] || { touch /tmp/unexpected; exit 1; }
[ ! -f /tmp/fail-usque ] || exit 1
mkdir "/proc/$$" || exit 1
trap 'rm -f "/proc/$$/"*; rmdir "/proc/$$"; exit 0' TERM
printf '%s\0' "$0" "$@" > "/proc/$$/cmdline"
ln -s "$0" "/proc/$$/exe"
echo usque > "/proc/$$/comm"
awk -v p="$$" 'BEGIN {printf "%s (usque) S",p; for (i=4;i<=22;i++) printf " %d",i; print ""}' > "/proc/$$/stat"
echo $$ > /opt/var/run/usque.pid
while :; do sleep 1; done
FAKE
chmod 755 "$root/opt/sbin/usque"
cp "$root/opt/sbin/usque" "$root/tmp/previous-binary"
reject_takeover() {
  if run_image /bin/sh "$@" > "$root/tmp/rejected" 2>&1; then echo 'unsafe takeover accepted' >&2; exit 1; fi
  cmp "$root/tmp/foreign" "$s97"
  cmp "$root/tmp/foreign" "$usq/on-connect.sh"
  cmp "$root/tmp/before-takeover" "$cfg"
  [ ! -e "$root/opt/etc/fsr/usque.owned" ]
}
before="$(cat "$root/opt/etc/fsr/backup/latest.path")"
run_image /bin/sh /src/install.sh --dry-run --takeover-usque > "$root/tmp/takeover-plan"
grep -q -- '--takeover-usque.*бэкап S97usque.*fsr.conf' "$root/tmp/takeover-plan"
cmp "$root/tmp/foreign" "$s97"
[ ! -e "$usqpid" ] && [ ! -e "$root/opt/etc/fsr/usque.owned" ] || exit 1
reject_takeover /src/install.sh --adopt --takeover-usque
reject_takeover -c 'REQUEST_METHOD=POST sh /src/install.sh --takeover-usque'
reject_takeover -c 'FSR_SELF_UPDATE=1 sh /src/install.sh --takeover-usque'
mkdir "$root/tmp/fsr-run/update.lock"
reject_takeover /src/install.sh --takeover-usque
rmdir "$root/tmp/fsr-run/update.lock"
reject_takeover -c 'FSR_BACKUP=/dev/null/blocked sh /src/install.sh --takeover-usque'
cp "$root/opt/var/run/fsr-lighttpd.pid" "$usqpid"
reject_takeover /src/install.sh --takeover-usque
kill -0 "$(cat "$usqpid")"
rm "$usqpid"
mv "$usq/on-connect.sh" "$root/tmp/original-hook"
ln -s "$root/tmp/original-hook" "$usq/on-connect.sh"
reject_takeover /src/install.sh --takeover-usque
rm "$usq/on-connect.sh"
mv "$root/tmp/original-hook" "$usq/on-connect.sh"
[ "$before" = "$(cat "$root/opt/etc/fsr/backup/latest.path")" ]
touch "$root/tmp/fail-usque"
reject_takeover /src/install.sh --takeover-usque
rm "$root/tmp/fail-usque"
[ ! -d "$root/tmp/fsr-run/update.lock" ]
# A live existing usque is accepted only with its own file, exe and argv.
run_image /opt/sbin/usque -c /opt/etc/usque/config.json nativetun -n usque0 </dev/null >/dev/null 2>&1 &
external_child=$!
sleep 1
external_pid="$(cat "$usqpid")"
rm "$usqpid"
reject_takeover /src/install.sh --takeover-usque
echo "$external_pid" > "$usqpid"
run_image /bin/sh /src/install.sh --takeover-usque --dry-run >/dev/null
printf '%s\0' /opt/sbin/usque -c /opt/etc/usque/peer.json nativetun -n usque0 > "$root/proc/$external_pid/cmdline"
reject_takeover /src/install.sh --takeover-usque
kill -0 "$external_pid"
printf '%s\0' /opt/sbin/usque --config=/opt/etc/usque/config.json nativetun --interface-name=usque0 \
  --interface-name=another > "$root/proc/$external_pid/cmdline"
reject_takeover /src/install.sh --takeover-usque
kill -0 "$external_pid"
printf '%s\0' /opt/sbin/usque --config=/opt/etc/usque/config.json nativetun --interface-name=usque0 \
  > "$root/proc/$external_pid/cmdline"
run_image /bin/sh /src/install.sh --takeover-usque
wait "$external_child" || exit 1
saved="$root$(cat "$root/opt/etc/fsr/backup/latest.path")"
cmp "$root/tmp/foreign" "$saved/S97usque"
cmp "$root/tmp/foreign" "$saved/takeover/on-connect.sh"
cmp "$root/tmp/before-takeover" "$saved/fsr.conf"
cmp "$root/tmp/before-takeover" "$cfg"
cmp "$root/tmp/previous-binary" "$root/opt/sbin/usque"
grep -qx '{"owner":"original"}' "$usq/config.json"
grep -qx 'Managed by FSR' "$root/opt/etc/fsr/usque.owned"
grep -qx '# Managed by FSR' "$s97"
grep -qx '# Managed by FSR' "$usq/on-connect.sh"
[ "$(cat "$usqpid")" != "$external_pid" ]
run_image /opt/etc/init.d/S97usque status | grep -q '^running'
run_image /opt/etc/init.d/S97usque stop
[ ! -e "$usqpid" ]
run_image /bin/sh /src/install.sh --adopt
[ ! -e "$root/opt/etc/fsr/usque.owned" ]
echo 'PASS: CLI transfer, dry run, lock, identity checks, failed start recovery and protected backup'

# Invalid snapshots must not change a single setting. A legacy snapshot
# must not confer ownership of an external service.
backup="$root/opt/etc/fsr/backup/restore-test"
mkdir -p "$backup"
cp "$root/opt/etc/fsr/fsr.conf" "$root/tmp/orig"
if run_image /bin/sh /opt/share/fsr/scripts/rollback.sh restore-test >/dev/null 2>&1; then exit 1; fi
mkdir "$backup/presets"
echo 192.0.2.77 > "$backup/presets/custom.list"
echo chatgpt.com > "$backup/presets/geo_exit.list"
if run_image /bin/sh /opt/share/fsr/scripts/rollback.sh restore-test >/dev/null 2>&1; then exit 1; fi
cmp "$root/tmp/orig" "$root/opt/etc/fsr/fsr.conf"
cp "$root/opt/etc/init.d/S97usque" "$root/tmp/orig-init"
echo 192.0.2.88 > "$root/opt/etc/fsr/presets/later.list"
echo keep > "$root/opt/etc/fsr/presets/keep.txt"
# Preserve the installer-selected table. Table 199 belongs to the peer route.
cp "$root/opt/etc/fsr/fsr.conf" "$backup/fsr.conf"
grep -qx 'ROUTE_TABLE="198"' "$backup/fsr.conf"
printf '\n# changed since checkpoint\n' >> "$root/opt/etc/fsr/fsr.conf"
printf '#!/bin/sh\necho "$1" > /tmp/restored-init\n' > "$backup/S97usque"
echo old-http > "$backup/lighttpd.conf"
echo old-dns > "$backup/fsr-smartdns.conf"
run_image /bin/sh /opt/share/fsr/scripts/rollback.sh restore-test
for file in fsr.conf lighttpd.conf smartdns.conf; do
  source="$file"
  if [ "$file" = smartdns.conf ]; then source=fsr-smartdns.conf; fi
  cmp "$backup/$source" "$root/opt/etc/fsr/$file"
  [ "$(stat -c %a "$root/opt/etc/fsr/$file")" = 600 ]
done
cmp "$root/tmp/orig-init" "$root/opt/etc/init.d/S97usque"
[ ! -e "$root/tmp/restored-init" ]
cmp "$backup/presets/custom.list" "$root/opt/etc/fsr/presets/custom.list"
cmp "$backup/presets/geo_exit.list" "$root/opt/etc/fsr/presets/geo_exit.list"
[ ! -e "$root/opt/etc/fsr/presets/later.list" ]
grep -qx keep "$root/opt/etc/fsr/presets/keep.txt"
echo 'PASS: rollback validates snapshots, restores only saved lists and leaves adopted services alone'
# Without a recorded FSR route neither the default nor a peer route is ours.
sed '/^ROUTE_TABLE=/d' "$root/opt/etc/fsr/fsr.conf" > "$backup/fsr.conf"
run_image /bin/sh /opt/share/fsr/scripts/rollback.sh restore-test
run_image /bin/sh -c 'ip link set usque0 up && ip route add default dev usque0 table 199'
[ ! -e "$root/opt/bin/opera-proxy" ]
run_image /bin/sh /opt/share/fsr/uninstall.sh
[ ! -e "$root/opt/etc/fsr" ] && [ ! -e "$root/opt/share/fsr" ] || exit 1
[ -x "$root/opt/sbin/lighttpd" ]
run_image /bin/sh -c 'ip route show table 199' > "$root/tmp/routes-after"
grep -Fq '203.0.113.0/24 dev br-lan' "$root/tmp/routes-after"
grep -q 'default dev usque0' "$root/tmp/routes-after"
run_image /bin/sh -c 'ip route del default dev usque0 table 199 && ip link set usque0 down'
echo 'PASS: legacy restore preserved both unowned routes'
grep -q 'fsr-masque' "$root/tmp/iptables-calls"
if [ -e "$root/tmp/unexpected" ]; then cat "$root/tmp/unexpected"; exit 1; fi
echo 'PASS: offline Entware panel install, paths and uninstall'
