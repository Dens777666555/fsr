#!/bin/sh
# FSR clean uninstaller — removes FSR completely without harming D2K or AdGuard Home
# Usage:
#   sh uninstall.sh               (removes FSR panel, routes, configs; keeps D2K & usque if installed separately)
#   sh uninstall.sh --with-usque  (also stops and removes S97usque & /opt/sbin/usque)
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

if [ -f /etc/openwrt_release ]; then
  PATH=/usr/sbin:/usr/bin:/sbin:/bin
  if [ -L /usr/share/fsr ] || [ -L /etc/fsr ] || [ -L /etc/init.d/fsr ] ||
     ! grep -qx 'FSR OpenWrt' /usr/share/fsr/.installed 2>/dev/null; then
    echo "[FSR] Не найдена установка FSR для OpenWrt. Ничего не удалено." >&2
    exit 1
  fi
  FSR_LIB=/usr/share/fsr/scripts/lib.sh
  . "$FSR_LIB"
  if [ -x "$FSR_INIT" ]; then
    "$FSR_INIT" disable
    "$FSR_INIT" stop
  fi
  # procd stop is best effort. Verify cleanup before removing the manager.
  "$FSR_SCRIPTS/opera-proxy.sh" stop
  "$FSR_SCRIPTS/routes-sync.sh" down
  rm -f /etc/init.d/fsr /usr/bin/fsr
  rm -rf /usr/share/fsr /etc/fsr /tmp/fsr-run
  rm -f /tmp/fsr.log /tmp/fsr-last-selfcheck.json
  echo "[FSR] FSR удалён. Внешний туннель, opera-proxy и системные службы сохранены."
  exit 0
fi

[ -d /opt/share/fsr ] || { echo "[FSR] Не найдена установка FSR." >&2; exit 1; }
echo "[FSR] Останавливаю веб-панель FSR, сторожок и локальный SmartDNS FSR..."
if [ -x /opt/share/fsr/scripts/opera-proxy.sh ]; then
  /opt/share/fsr/scripts/opera-proxy.sh stop
fi
[ -x /opt/etc/init.d/S96fsr ] && /opt/etc/init.d/S96fsr stop >/dev/null 2>&1 || true
[ -x /opt/share/fsr/scripts/smartdns-sync.sh ] && /opt/share/fsr/scripts/smartdns-sync.sh stop >/dev/null 2>&1 || true

echo "[FSR] Снимаю маршруты и правила фаервола FSR (Fail-Open)..."
[ -x /opt/share/fsr/scripts/routes-sync.sh ] && /opt/share/fsr/scripts/routes-sync.sh down >/dev/null 2>&1 || true

if [ "$WITH_USQUE" = "1" ]; then
  echo "[FSR] Останавливаю и удаляю S97usque..."
  [ -x /opt/etc/init.d/S97usque ] && /opt/etc/init.d/S97usque stop >/dev/null 2>&1 || true
  rm -f /opt/etc/init.d/S97usque /opt/sbin/usque
fi


echo "[FSR] Удаляю файлы FSR..."
rm -f /opt/etc/init.d/S96fsr /opt/etc/ndm/netfilter.d/114-fsr-fw.sh /opt/bin/fsr
rm -rf /opt/share/fsr /opt/etc/fsr /tmp/fsr-run /tmp/fsr-src /tmp/fsr.log /tmp/fsr-lighttpd.log /tmp/fsr-last-selfcheck.json

echo "[FSR] Готово! FSR полностью удалён. Сторонние службы (D2K, AdGuard) не затронуты."
