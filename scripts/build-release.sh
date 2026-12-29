#!/bin/sh
# Development only. Usage: sh scripts/build-release.sh [output-directory]
set -eu
unset TAR_OPTIONS
ROOT="$(CDPATH= cd "$(dirname "$0")/.." && pwd)"
OUT="${1:-$ROOT/dist}"
mkdir -p "$OUT"
OUT="$(CDPATH= cd "$OUT" && pwd)"
cd "$ROOT"
. ./scripts/updater.sh
version="$(sed -n 's/^FSR_VERSION=//p' scripts/lib.sh)"
fsr_update_newer "$version" 0.0.0 || { echo "Invalid FSR_VERSION" >&2; exit 1; }
asset="fsr-v$version.tar.gz"
UPD_WORK="$(mktemp -d "$OUT/.build.XXXXXX")"
trap 'rm -rf "$UPD_WORK"' 0
trap 'exit 1' HUP INT TERM

# Package only the installation payload and distribution notices. Never recurse
# through a working tree containing credentials, experiments or local presets.
set -- install.sh uninstall.sh bin/fsr LICENSE THIRD_PARTY_NOTICES.md CHANGELOG.md SECURITY.md \
  README.md README.en.md README.zh.md README.ar.md README.fa.md \
  etc/fsr.conf.example etc/lighttpd.conf.template etc/init.d/S96fsr etc/init.d/S97usque \
  etc/init.d/fsr.openwrt etc/luci/luci-app-fsr.json etc/luci/fsr.js etc/ndm/114-fsr-fw.sh etc/presets/telegram.list \
  etc/presets/youtube.list etc/presets/iptv.list etc/presets/custom.list etc/presets/exclude_clients.list etc/presets/geo_exit.list \
  scripts/lib.sh scripts/platform.sh scripts/luci.sh scripts/d2k-report.sh scripts/dns-lan.sh scripts/dnsmasq.sh scripts/opera-routes.sh scripts/opera-proxy.sh scripts/rollback-arm.sh \
  scripts/rollback.sh scripts/routes-sync.sh scripts/selfcheck.sh scripts/smartdns-sync.sh \
  scripts/warp-country.sh scripts/warp-probe.sh scripts/updater.sh scripts/usque-openwrt.sh scripts/usque-watchdog.sh \
  www/index.html www/i18n.js www/cgi-bin/api.cgi www/assets.js www/manifest.json www/favicon.svg
for file do
  [ -f "$file" ] && [ ! -L "$file" ] || { echo "Missing or unsafe file: $file" >&2; exit 1; }
done
tar -czf "$UPD_WORK/$asset" "$@"
(cd "$UPD_WORK" && sha256sum "$asset" > SHA256SUMS && sha256sum -c SHA256SUMS)
fsr_update_stage_panel "$UPD_WORK/$asset"
[ "$UPD_ROOT" = . ]
for file do cmp "$file" "$UPD_PANEL/$file"; done
for file in "$asset" SHA256SUMS; do
  [ ! -d "$OUT/$file" ] && [ ! -L "$OUT/$file" ] || exit 1
done
mv -f "$UPD_WORK/$asset" "$OUT/$asset"
mv -f "$UPD_WORK/SHA256SUMS" "$OUT/SHA256SUMS"
printf 'Validated %s/%s\n' "$OUT" "$asset"
