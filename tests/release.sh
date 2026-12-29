#!/bin/sh
# Validate the actual distribution, plus both layouts accepted by the updater.
set -eu
ROOT="$(CDPATH= cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"
box="$(mktemp -d "${TMPDIR:-/tmp}/fsr-release.XXXXXX")"
trap 'rm -rf "$box"' 0
. ./scripts/updater.sh
version="$(sed -n 's/^FSR_VERSION=//p' scripts/lib.sh)"
asset="fsr-v$version.tar.gz"
sh scripts/build-release.sh "$box/out"
(cd "$box/out" && sha256sum -c SHA256SUMS)
tar -tzf "$box/out/$asset" > "$box/list"
for path in install.sh bin/fsr etc/init.d/S97usque www/cgi-bin/api.cgi www/i18n.js etc/luci/luci-app-fsr.json etc/luci/fsr.js scripts/luci.sh scripts/d2k-report.sh scripts/dns-lan.sh scripts/dnsmasq.sh scripts/updater.sh scripts/warp-probe.sh scripts/warp-country.sh scripts/opera-routes.sh etc/presets/geo_exit.list; do
  grep -Fxq "$path" "$box/list"
done
if grep -Eq '(^|/)(\.git|\.github|local|dist|tests|tools)(/|$)|\.(log|tmp|swp|bak|ovpn|env|wg)$|vpngate-cache\.json$|config\.json$|/fsr\.conf$' "$box/list"; then
  echo "Unexpected release contents" >&2
  exit 1
fi
UPD_WORK="$box/flat"
mkdir "$UPD_WORK"
fsr_update_stage_panel "$box/out/$asset"
[ "$UPD_ROOT" = . ]
cmp scripts/lib.sh "$UPD_PANEL/scripts/lib.sh"
prefix="fsr-$version"
mkdir "$box/src" "$box/src/$prefix"
cp install.sh "$box/src/$prefix/"
tar -czf "$box/nested.tar.gz" -C "$box/src" "$prefix"
UPD_WORK="$box/nested"
mkdir "$UPD_WORK"
fsr_update_stage_panel "$box/nested.tar.gz"
[ "$UPD_ROOT" = "$prefix" ]
cmp install.sh "$UPD_PANEL/install.sh"
# Exercise the actual Git tree, including the extended headers in git archive.
if command -v git >/dev/null 2>&1 && git rev-parse --verify HEAD >/dev/null 2>&1; then
  git archive --format=tar.gz --prefix="$prefix/" -o "$box/github.tar.gz" HEAD
  UPD_WORK="$box/github"
  mkdir "$UPD_WORK"
  fsr_update_stage_panel "$box/github.tar.gz"
  [ "$UPD_ROOT" = "$prefix" ] && [ -s "$UPD_PANEL/scripts/lib.sh" ] || exit 1
fi
touch "$box/src/outside"
tar -czf "$box/mixed.tar.gz" -C "$box/src" "$prefix" outside
if fsr_update_tar_safe "$box/mixed.tar.gz"; then exit 1; fi
mkdir "$box/src/other"
cp install.sh "$box/src/other/"
tar -czf "$box/two.tar.gz" -C "$box/src" "$prefix" other
if fsr_update_tar_safe "$box/two.tar.gz"; then exit 1; fi
# MSYS may emulate symlinks by copying files. Exercise actual links on Linux.
if [ "$(uname -s)" = Linux ]; then
  ln -s ../outside "$box/src/$prefix/link"
  tar -czf "$box/link.tar.gz" -C "$box/src" "$prefix"
  if fsr_update_tar_safe "$box/link.tar.gz"; then exit 1; fi
  if command -v busybox >/dev/null; then
    (
      tar() { busybox tar "$@"; }
      UPD_WORK="$box/busybox"
      mkdir "$UPD_WORK"
      fsr_update_stage_panel "$box/out/$asset"
      cmp install.sh "$UPD_PANEL/install.sh"
      if fsr_update_tar_safe "$box/link.tar.gz"; then exit 1; fi
      UPD_WORK="$box/busybox-nested"
      mkdir "$UPD_WORK"
      fsr_update_stage_panel "$box/nested.tar.gz"
      cmp install.sh "$UPD_PANEL/install.sh"
    )
  fi
fi
echo "PASS: verified flat release and GitHub wrapper, refused unrelated members"
