#!/bin/sh
# Sourced only for OpenWrt lifecycle changes, under the caller's FSR lock.
FSR_LUCI_MENU=/usr/share/luci/menu.d/luci-app-fsr.json
FSR_LUCI_VIEW=/www/luci-static/resources/view/fsr.js

fsr_luci_dir() {
  [ "$FSR_PLATFORM" = openwrt ] && [ -d "$1" ] &&
    [ "$(readlink -f "$1")" = "$1" ]
}

fsr_luci_owned() {
  [ -f "$1" ] && [ ! -L "$1" ] && [ -f "$FSR_SHARE/luci.sha256" ] &&
    [ ! -L "$FSR_SHARE/luci.sha256" ] &&
    _digest="$(sha256sum "$1")" && grep -Fxq "$_digest" "$FSR_SHARE/luci.sha256"
}

fsr_luci_clear_cache() (
  set +f
  for _cache in /tmp/luci-indexcache*; do
    if [ -f "$_cache" ] || [ -L "$_cache" ]; then rm -f "$_cache" || exit 1; fi
  done
)

fsr_luci_sync() (
  # A missing or third-party LuCI installation must not block the panel.
  fsr_luci_dir "${FSR_LUCI_MENU%/*}" && fsr_luci_dir "${FSR_LUCI_VIEW%/*}" || exit 0
  for _file in "$FSR_LUCI_MENU" "$FSR_LUCI_VIEW"; do
    if [ -e "$_file" ] || [ -L "$_file" ]; then
      if ! fsr_luci_owned "$_file"; then
        echo "[FSR] LuCI: сохраняю сторонний файл $_file" >&2
        exit 0
      fi
    fi
  done
  [ ! -L "$FSR_SHARE/luci" ] && [ ! -L "$FSR_SHARE/luci.sha256" ] || exit 1
  if [ -n "${2:-}" ]; then
    # Retain the templates for port changes and configuration rollback.
    mkdir -p "$FSR_SHARE/luci" &&
      fsr_restore_file "$2/fsr.js" "$FSR_SHARE/luci/fsr.js" 644 &&
      fsr_restore_file "$2/luci-app-fsr.json" "$FSR_SHARE/luci/luci-app-fsr.json" 644 || exit 1
    # Before LuCI support the running updater only restored FSR_SHARE.
    # Keep the first menu inside that snapshot boundary until it commits.
    _worker="$FSR_RUN/prev-fsr/share/scripts/updater.sh"
    if [ "${FSR_SELF_UPDATE:-0}" = 1 ] && [ ! -e "$FSR_SHARE/luci.sha256" ] &&
       [ -f "$_worker" ] && ! grep -q '^fsr_update_clean_luci()' "$_worker"; then
      [ ! -L "$FSR_SHARE/luci/pending" ] && mkdir -p "$FSR_SHARE/luci/pending" || exit 1
      exit 0
    fi
  fi
  fsr_valid_port "$1" && fsr_ensure_run_dir || exit 1
  _tmp="$(mktemp -d "$FSR_RUN/luci.XXXXXX")" || exit 1
  trap 'rm -rf "$_tmp"' 0
  sed "s/__FSR_PORT__/$1/g" "$FSR_SHARE/luci/fsr.js" > "$_tmp/fsr.js" &&
    [ -s "$_tmp/fsr.js" ] || exit 1
  # Publish the view before exposing the menu. Keep the old version on error.
  if [ -f "$FSR_LUCI_VIEW" ]; then cp -p "$FSR_LUCI_VIEW" "$_tmp/view.old" || exit 1; fi
  if [ -f "$FSR_LUCI_MENU" ]; then cp -p "$FSR_LUCI_MENU" "$_tmp/menu.old" || exit 1; fi
  if fsr_restore_file "$_tmp/fsr.js" "$FSR_LUCI_VIEW" 644 &&
     fsr_restore_file "$FSR_SHARE/luci/luci-app-fsr.json" "$FSR_LUCI_MENU" 644 &&
     sha256sum "$FSR_LUCI_MENU" "$FSR_LUCI_VIEW" > "$_tmp/owned" &&
     fsr_restore_file "$_tmp/owned" "$FSR_SHARE/luci.sha256" 600; then
    fsr_luci_clear_cache
  else
    if [ -f "$_tmp/menu.old" ]; then fsr_restore_file "$_tmp/menu.old" "$FSR_LUCI_MENU"
    else rm -f "$FSR_LUCI_MENU"; fi
    if [ -f "$_tmp/view.old" ]; then fsr_restore_file "$_tmp/view.old" "$FSR_LUCI_VIEW"
    else rm -f "$FSR_LUCI_VIEW"; fi
    exit 1
  fi
)

fsr_luci_remove() (
  [ "$FSR_PLATFORM" = openwrt ] && [ -f "$FSR_SHARE/luci.sha256" ] || exit 0
  for _file in "$FSR_LUCI_MENU" "$FSR_LUCI_VIEW"; do
    if fsr_luci_dir "${_file%/*}" && fsr_luci_owned "$_file"; then
      rm -f "$_file" || exit 1
    fi
  done
  fsr_luci_clear_cache
)
