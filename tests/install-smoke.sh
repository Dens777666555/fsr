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

# Record the procd arguments. PID 1 is this CI namespace's shell, only probed with kill -0.
cat > "$root/etc/rc.common" <<'RC'
#!/bin/sh
extra_command() { :; }
procd_open_instance() { echo "instance $*" >> /tmp/params; }
procd_close_instance() { :; }
procd_set_param() {
  echo "$*" >> /tmp/params
  if [ "$1" = pidfile ]; then echo 1 > "$2"; fi
}
. "$1"
case "$2" in
  enable|disable) echo "$2" >> /tmp/params ;;
  restart) start_service ;;
  stop) stop_service ;;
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

# Refuse to adopt a same-named file or a non-FSR installation.
printf 'unrelated\n' > "$root/usr/bin/fsr"
if run_image /bin/sh /src/install.sh --adopt --dry-run >/dev/null 2>&1; then exit 1; fi
grep -qx unrelated "$root/usr/bin/fsr"
rm "$root/usr/bin/fsr"
run_image /bin/sh /src/install.sh --dry-run --adopt
[ ! -e "$root/etc/fsr" ] && [ ! -e "$root/usr/share/fsr" ] || exit 1
run_image /bin/sh -c 'ip route show table 199' | grep -F '203.0.113.0/24 dev br-lan'
run_image /bin/sh /src/install.sh --adopt
echo 'Checking procd parameters and installed settings'
grep -q 'command /usr/sbin/uhttpd .* -p 192.0.2.1:8095 -p 127.0.0.1:8095 -h /usr/share/fsr/www .* -x /cgi-bin' "$root/tmp/params" ||
  { echo 'bad panel command' >&2; exit 1; }
for expected in 'LAN_IFACE="br-lan"' 'ROUTE_TABLE="198"' 'OPERA_ENABLED="0"'; do
  grep -q "^$expected" "$root/etc/fsr/fsr.conf" || { echo "missing $expected" >&2; exit 1; }
done
echo 'Checking optional binaries, CGI permissions and static assets'
[ ! -e "$root/usr/bin/opera-proxy" ] && [ ! -e "$root/usr/share/fsr/bin/usque" ] || exit 1
[ -x "$root/usr/share/fsr/www/cgi-bin/api.cgi" ]
[ -x "$root/usr/share/fsr/scripts/updater.sh" ]
cmp www/i18n.js "$root/usr/share/fsr/www/i18n.js"
printf 'owner\n' > "$root/usr/bin/opera-proxy"
printf '192.0.2.78\n' > "$root/etc/fsr/presets/custom.list"
run_image /bin/sh /src/install.sh
grep -q '192.0.2.78' "$root/etc/fsr/presets/custom.list"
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

# Reuse the same BusyBox image with Entware instead. No network or real daemons.
rm -f "$root/usr/sbin/iptables" "$root/etc/openwrt_release" "$root/usr/sbin/curl" "$root/usr/sbin/jq"
printf '#!/bin/sh\necho "$*" >> /tmp/iptables-calls\nexit 1\n' > "$root/usr/sbin/iptables"
chmod 755 "$root/usr/sbin/iptables"
mkdir -p "$root/opt/etc/init.d" "$root/opt/sbin" "$root/opt/bin"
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
sleep 60 </dev/null >/dev/null 2>&1 &
echo $! > /opt/var/run/fsr-lighttpd.pid
LIGHTTPD
chmod 755 "$root/opt/bin/opkg" "$root/opt/sbin/lighttpd"
run_image /bin/sh /src/install.sh --adopt
[ -x "$root/opt/etc/init.d/S96fsr" ] && [ -x "$root/opt/bin/fsr" ] || exit 1
grep -q '^LAN_IFACE="br0"' "$root/opt/etc/fsr/fsr.conf"
cmp www/i18n.js "$root/opt/share/fsr/www/i18n.js"
[ -x "$root/opt/share/fsr/scripts/updater.sh" ]
mkdir -p "$root/tmp/fsr-run/update.lock"
cp "$root/opt/etc/fsr/fsr.conf" "$root/tmp/before"
run_image /bin/sh -c 'FSR_SELF_UPDATE=1 sh /src/install.sh --adopt'
cmp "$root/tmp/before" "$root/opt/etc/fsr/fsr.conf"
rmdir "$root/tmp/fsr-run/update.lock"
[ ! -e "$root/opt/etc/fsr/usque.owned" ]
# Feed the real install_usque path an offline ZIP and its SHA-256 manifest.
# A pre-existing init stub keeps this test from starting a real tunnel.
mkdir -p "$root/opt/etc/usque"
echo '{}' > "$root/opt/etc/usque/config.json"
printf '#!/bin/sh\nexit 0\n' > "$root/opt/etc/init.d/S97usque"
chmod 755 "$root/opt/etc/init.d/S97usque"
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
# Self-updating from 0.3.1 passes --adopt and holds the old lock.
mkdir -p "$root/tmp/fsr-run/updater.lock"
run_image /bin/sh -c 'FSR_SELF_UPDATE=1 sh /src/install.sh --adopt'
rmdir "$root/tmp/fsr-run/updater.lock"
grep -qx 'Managed by FSR' "$root/opt/etc/fsr/usque.owned"
run_image /bin/sh /src/install.sh --adopt
[ ! -e "$root/opt/etc/fsr/usque.owned" ]
echo 'PASS: Entware HTTPS installer, usque ownership, legacy handover and explicit adoption'

# Restore all four protected paths with a private no-op service.
backup="$root/opt/etc/fsr/backup/restore-test"
mkdir -p "$backup"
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
cmp "$backup/S97usque" "$root/opt/etc/init.d/S97usque"
[ "$(stat -c %a "$root/opt/etc/init.d/S97usque")" = 755 ]
grep -qx restart "$root/tmp/restored-init"
echo 'PASS: rollback restored config, service, isolated DNS and HTTP modes'
# Legacy backups can omit ROUTE_TABLE. Uninstall must remove the FSR default
# while preserving the independent route in the fallback table.
sed '/^ROUTE_TABLE=/d' "$root/opt/etc/fsr/fsr.conf" > "$backup/fsr.conf"
run_image /bin/sh /opt/share/fsr/scripts/rollback.sh restore-test
run_image /bin/sh -c 'ip link set usque0 up && ip route add default dev usque0 table 199'
[ ! -e "$root/opt/bin/opera-proxy" ]
run_image /bin/sh /opt/share/fsr/uninstall.sh
[ ! -e "$root/opt/etc/fsr" ] && [ ! -e "$root/opt/share/fsr" ] || exit 1
[ -x "$root/opt/sbin/lighttpd" ]
run_image /bin/sh -c 'ip route show table 199' > "$root/tmp/routes-after"
grep -Fq '203.0.113.0/24 dev br-lan' "$root/tmp/routes-after"
if grep -q 'default dev usque0' "$root/tmp/routes-after"; then exit 1; fi
run_image /bin/sh -c 'ip link set usque0 down'
echo 'PASS: restoring a legacy backup retained the peer route and removed only the FSR default'
grep -q 'fsr-masque' "$root/tmp/iptables-calls"
if [ -e "$root/tmp/unexpected" ]; then cat "$root/tmp/unexpected"; exit 1; fi
echo 'PASS: offline Entware panel install, paths and uninstall'
