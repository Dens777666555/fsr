#!/bin/sh
# FSR clean uninstaller — removes FSR completely without harming D2K or AdGuard Home
# Usage:
#   sh uninstall.sh               (removes FSR panel, routes, configs; keeps D2K & usque if installed separately)
#   sh uninstall.sh --with-usque  (also remove the FSR-owned Keenetic binary)
set -e
PATH=/opt/sbin:/opt/bin:/usr/sbin:/usr/bin:/sbin:/bin
export PATH

WITH_USQUE=0
for arg in "$@"; do
  case "$arg" in
    --with-usque) WITH_USQUE=1 ;;
    --help|-h)
      echo "Usage: $0 [--with-usque]"
      exit 0
      ;;
  esac
done

die() { echo "[FSR] $*" >&2; exit 1; }

if [ -f /etc/openwrt_release ]; then
  if [ -L /usr/share/fsr ] || [ -L /etc/fsr ] || [ -L /etc/init.d/fsr ] ||
     ! grep -qx 'FSR OpenWrt' /usr/share/fsr/.installed 2>/dev/null; then
    die "Не найдена установка FSR для OpenWrt."
  fi
  FSR_LIB=/usr/share/fsr/scripts/lib.sh
else
  [ ! -L /opt/share/fsr ] && [ ! -L /opt/etc/fsr ] && [ ! -L /opt/etc/init.d/S96fsr ] ||
    die "Пути установки FSR заняты символическими ссылками."
  FSR_LIB=/opt/share/fsr/scripts/lib.sh
fi
[ -f "$FSR_LIB" ] || die "Не найдена установка FSR."
. "$FSR_LIB"
fsr_begin_operation || die "Другая операция FSR ещё выполняется."
fsr_load_conf

# Do not remove any control files until all required stops and route cleanup
# have succeeded. Keep even the init script on failure so removal can be retried.
# Restore DNS before stopping the supervisor or removing any recovery data.
"$FSR_SCRIPTS/smartdns-sync.sh" stop || die "Не удалось восстановить DNS локальной сети."
owned=0
if fsr_usque_owned; then owned=1; fi
if [ "$FSR_PLATFORM" = keenetic_entware ] && [ "$owned" = 1 ]; then
  if [ -x /opt/etc/init.d/S97usque ] && grep -qx '# Managed by FSR' /opt/etc/init.d/S97usque; then
    /opt/etc/init.d/S97usque stop || die "Не удалось остановить usque."
  else
    fsr_stop_pid /opt/var/run/usque.pid usque || die "Не удалось остановить usque."
  fi
  if fsr_pid_running /opt/var/run/usque.pid usque; then die "usque ещё работает."; fi
fi
[ -x "$FSR_INIT" ] && "$FSR_INIT" stop || die "Не удалось остановить службу FSR."
"$FSR_SCRIPTS/opera-proxy.sh" stop || die "Не удалось остановить Opera Proxy."
[ ! -e "$FSR_RUN/dns.rules" ] && [ ! -e "$FSR_ETC/dnsmasq.before-lan" ] ||
  die "Остались настройки DNS FSR. Сохраняю файлы для восстановления."
"$FSR_SCRIPTS/routes-sync.sh" down || die "Не удалось очистить маршруты FSR."
# A lost or reused PID file cannot prove that usque stopped. Keep the
# management files if the original tunnel is still using our callbacks.
tunnel_running() (
  [ "$owned" = 1 ] || exit 1
  set +f
  for _dir in /proc/[1-9]*; do
    [ -r "$_dir/cmdline" ] || continue
    if [ -r "$_dir/comm" ]; then
      IFS= read -r _name 2>/dev/null < "$_dir/comm" || continue
      case "$_name" in usque|warp-cli) ;; *) continue ;; esac
    fi
    fsr_owns_pid "${_dir##*/}" usque && exit 0
  done
  exit 1
)
for _pass in 1 2 3 4; do
  if fsr_pid_running "$FSR_PID" panel || fsr_pid_running "$FSR_RUN/watchdog.pid" watchdog ||
     tunnel_running; then
    [ "$_pass" != 4 ] || die "Процессы FSR ещё работают."
    sleep 1
  else
    break
  fi
done

if [ "$FSR_PLATFORM" = openwrt ]; then
  if [ -f "$FSR_SHARE/luci.sha256" ]; then
    . "$FSR_SCRIPTS/luci.sh"
    fsr_luci_remove || die "Не удалось удалить пункт FSR из LuCI."
  fi
  "$FSR_INIT" disable || die "Не удалось отключить автозапуск FSR."
  rm -f /etc/init.d/fsr /usr/bin/fsr
  if [ "$owned" = 0 ] && { [ -e /usr/share/fsr/bin/usque ] || [ -e /etc/fsr/usque ]; }; then
    # Legacy or manually populated private paths without ownership proof.
    for _entry in /usr/share/fsr/* /etc/fsr/*; do
      case "$_entry" in /usr/share/fsr/bin|/etc/fsr/usque) continue ;; esac
      rm -rf "$_entry"
    done
    rm -f /usr/share/fsr/.installed
  else
    rm -rf /usr/share/fsr /etc/fsr
  fi
else
  if [ "$owned" = 1 ]; then
    rm -f /opt/etc/init.d/S97usque
    for _hook in /opt/etc/usque/on-connect.sh /opt/etc/usque/on-disconnect.sh; do
      if grep -qx '# Managed by FSR' "$_hook" 2>/dev/null; then rm -f "$_hook"; fi
    done
    if [ "$WITH_USQUE" = 1 ]; then rm -f /opt/sbin/usque; fi
  fi
  rm -f /opt/etc/init.d/S96fsr /opt/etc/ndm/netfilter.d/114-fsr-fw.sh /opt/bin/fsr
  rm -rf /opt/share/fsr /opt/etc/fsr
  rm -f /tmp/fsr-lighttpd.log
fi
# Only the isolated instance writes these two paths. Never follow a link.
for _log in /tmp/fsr-smartdns.log /tmp/fsr-smartdns.log.1; do
  if [ ! -L "$_log" ] && [ -f "$_log" ]; then
    rm -f "$_log" || die "Не удалось удалить $_log."
  fi
done
rm -f /tmp/fsr.log /tmp/fsr-last-selfcheck.json
trap - 0 HUP INT TERM
rm -rf /tmp/fsr-run
echo "[FSR] FSR удалён. Внешние службы сохранены."
