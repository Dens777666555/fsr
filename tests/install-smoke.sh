#!/bin/sh
# Offline chroot smoke test. No mounts or host services used. Requires busybox-static.
set -eu
[ "$(readlink /proc/self/ns/net)" != "${1:?run via tests/linux-netns.sh}" ] || exit 1
root="$(mktemp -d)"
trap 'rm -rf "$root"' 0
mkdir -p "$root/bin" "$root/sbin" "$root/usr/bin" "$root/usr/sbin" "$root/etc/init.d" \
  "$root/etc/config" "$root/etc/ssl/certs" "$root/lib/functions" "$root/tmp" "$root/dev" "$root/src"
cp "$(command -v busybox)" "$root/bin/busybox"
for app in sh cat chmod basename cp date dirname grep sort head tail cut awk sed ls \
           ip mv rm tr ln mkdir rmdir mktemp unzip sha256sum uname wc sleep touch readlink; do
  ln -s busybox "$root/bin/$app"
done
cp -R scripts etc bin www install.sh uninstall.sh "$root/src/"
run_image() {
  env -i PATH=/usr/sbin:/usr/bin:/sbin:/bin chroot "$root" "$@"
}
: > "$root/dev/null"
printf '%032d' 1 > "$root/dev/urandom"
printf '24.10\n' > "$root/etc/openwrt_release"
printf 'fixture\n' > "$root/etc/ssl/certs/ca-certificates.crt"
printf 'owner\n' > "$root/etc/config/uhttpd"
printf 'owner\n' > "$root/etc/config/firewall"
: > "$root/lib/functions/procd.sh"

# Simulate procfs in the chroot. Use short-lived real children for kill -0
# and TERM. No host daemon or host /proc is visible to these scripts.
mkdir -p "$root/proc/net"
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
    fsr_stop_pid "$2" panel || exit 1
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
[ ! -e "$root/etc/fsr/backup" ] || exit 1
run_image /bin/sh /src/install.sh --adopt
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
[ -x "$root/usr/share/fsr/scripts/warp-probe.sh" ]
[ -x "$root/usr/share/fsr/scripts/warp-country.sh" ]
cmp www/i18n.js "$root/usr/share/fsr/www/i18n.js"
printf 'owner\n' > "$root/usr/bin/opera-proxy"
[ -f "$root/etc/fsr/presets/geo_exit.list" ]
echo store.supercell.com > "$root/etc/fsr/presets/geo_exit.list"
printf '192.0.2.78\n' > "$root/etc/fsr/presets/custom.list"
run_image /bin/sh /src/install.sh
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
mv "$root/usr/share/fsr/.installed" "$root/tmp/installed"
printf 'unknown\n' > "$root/usr/share/fsr/.installed"
if run_image /bin/sh /usr/share/fsr/uninstall.sh >/dev/null 2>&1; then exit 1; fi
mv "$root/tmp/installed" "$root/usr/share/fsr/.installed"
run_image /bin/sh /usr/share/fsr/uninstall.sh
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
# Foreign file inside /etc/fsr must still block resumption.
printf 'foreign\n' > "$root/etc/fsr/foreign"
if run_image /bin/sh /src/install.sh --adopt >/dev/null 2>&1; then exit 1; fi
rm "$root/etc/fsr/foreign"
# Corrupted initial snapshot must also block resumption.
mv "$root/etc/fsr/backup/initial/fsr.conf" "$root/tmp/initial.orig"
: > "$root/etc/fsr/backup/initial/fsr.conf"
if run_image /bin/sh /src/install.sh --adopt >/dev/null 2>&1; then exit 1; fi
mv "$root/tmp/initial.orig" "$root/etc/fsr/backup/initial/fsr.conf"
# Intact initial snapshot allows clean resumption and stays untouched.
run_image /bin/sh /src/install.sh --adopt
cmp "$root/tmp/initial.saved" "$root/etc/fsr/backup/initial/fsr.conf"
grep -qx 'MOD_D2K="1"' "$root/etc/fsr/fsr.conf"
run_image /bin/sh /src/install.sh --adopt
[ "$(cat "$root/tmp/apk.calls")" = "$(printf 'update\nadd ca-bundle\nupdate\nadd ca-bundle')" ]
run_image /bin/sh /usr/share/fsr/uninstall.sh
[ ! -e "$root/tmp/unexpected" ] && [ -x "$root/etc/init.d/d2k" ] || exit 1
grep -qx 'MODE=apply' "$root/opt/d2k/config"
rm "$root/etc/init.d/d2k" "$root/opt/d2k/config" "$root/usr/bin/apk"
rmdir "$root/opt/d2k"
echo 'PASS: OpenWrt apk respects inventory, dry run, backup and existing D2K'

# Reuse the same BusyBox image with Entware instead. No network or real daemons.
rm -f "$root/usr/sbin/iptables" "$root/etc/openwrt_release" "$root/usr/sbin/curl" "$root/usr/sbin/jq"
printf '#!/bin/sh\necho "$*" >> /tmp/iptables-calls\nexit 1\n' > "$root/usr/sbin/iptables"
chmod 755 "$root/usr/sbin/iptables"
mkdir -p "$root/opt/etc/init.d" "$root/opt/sbin" "$root/opt/bin" "$root/opt/etc/ndm/netfilter.d"
cat > "$root/opt/bin/opkg" <<'OPKG'
#!/bin/sh
case "$1" in
  print-architecture) echo 'arch mipsel_24kc 10' ;;
  list-installed) for p in lighttpd lighttpd-mod-cgi jq curl ca-bundle; do echo "$p - 1"; done ;;
  status) exit 0 ;;
  *) echo "unexpected opkg: $*" >> /tmp/unexpected; exit 1 ;;
esac
OPKG
cat > "$root/opt/sbin/lighttpd" <<'LIGHTTPD'
#!/bin/sh
[ "$1" = -f ] && [ "$2" = /opt/etc/fsr/lighttpd.conf ] || exit 1
fake-panel /opt/var/run/fsr-lighttpd.pid "$0" "$@" </dev/null >/dev/null 2>&1 &
LIGHTTPD
chmod 755 "$root/opt/bin/opkg" "$root/opt/sbin/lighttpd"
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
failed_removal opt/etc/init.d/S96fsr
failed_removal opt/share/fsr/scripts/routes-sync.sh
run_image /bin/sh /opt/share/fsr/uninstall.sh --with-usque
cmp "$root/tmp/foreign" "$root/opt/etc/init.d/S97usque"
cmp "$root/tmp/foreign" "$root/opt/sbin/usque"
grep -qx '{"owner":"external"}' "$root/opt/etc/usque/config.json"
[ ! -e "$root/tmp/unexpected" ]
echo 'PASS: external usque preserved, failed service stop and route cleanup keep all controls'
rm "$root/opt/etc/init.d/S97usque" "$root/opt/sbin/usque" "$root/opt/etc/usque/config.json"
# Feed the real install_usque path an offline ZIP and its SHA-256 manifest.
printf '#!/bin/sh\necho "usque version: v2.0.0"\n' > "$root/tmp/usque"
(cd "$root/tmp" && zip -q usque_2.0.0_linux_mipsle.zip usque && sha256sum usque_2.0.0_linux_mipsle.zip > checksums.txt)
cat > "$root/opt/bin/curl" <<'CURL'
#!/bin/sh
case "$*" in
  *"--proto =https --proto-redir =https"*) ;;
  *) echo 'unrestricted curl' >> /tmp/unexpected; exit 1 ;;
esac
case "$*" in
  *https://api.github.com/*) echo '{}' ;;
  *https://fixture/*) cp "/tmp/${7##*/}" "$9" ;;
  *) exit 1 ;;
esac
CURL
cat > "$root/opt/bin/jq" <<'JQ'
#!/bin/sh
case "$*" in
  *tag_name*) echo v2.0.0 ;;
  *checksums.txt*) echo https://fixture/checksums.txt ;;
  *browser_download_url*) echo https://fixture/usque_2.0.0_linux_mipsle.zip ;;
  *endswith*) echo usque_2.0.0_linux_mipsle.zip ;;
esac
JQ
chmod 755 "$root/opt/bin/curl" "$root/opt/bin/jq"
run_image /bin/sh /src/install.sh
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
