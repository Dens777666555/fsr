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

echo "[FSR] Останавливаю веб-панель FSR, сторожок и локальный SmartDNS FSR..."
[ -x /opt/etc/init.d/S96fsr ] && /opt/etc/init.d/S96fsr stop >/dev/null 2>&1 || true
[ -x /opt/share/fsr/scripts/smartdns-sync.sh ] && /opt/share/fsr/scripts/smartdns-sync.sh stop >/dev/null 2>&1 || true

echo "[FSR] Снимаю маршруты и правила фаервола FSR (Fail-Open)..."
[ -x /opt/share/fsr/scripts/routes-sync.sh ] && /opt/share/fsr/scripts/routes-sync.sh down >/dev/null 2>&1 || true

if [ "$WITH_USQUE" = "1" ]; then
  echo "[FSR] Останавливаю и удаляю S97usque..."
  [ -x /opt/etc/init.d/S97usque ] && /opt/etc/init.d/S97usque stop >/dev/null 2>&1 || true
  rm -f /opt/etc/init.d/S97usque /opt/sbin/usque
fi

# Restore S80lighttpd if it was executable before FSR installation, or warn v0.1.0 upgraders
if [ -f /opt/etc/fsr/backup/initial/s80lighttpd.was_exec ]; then
  if [ "$(cat /opt/etc/fsr/backup/initial/s80lighttpd.was_exec)" = "1" ] && [ -f /opt/etc/init.d/S80lighttpd ]; then
    chmod +x /opt/etc/init.d/S80lighttpd 2>/dev/null || true
    /opt/etc/init.d/S80lighttpd start >/dev/null 2>&1 || true
    echo "[FSR] Штатный S80lighttpd восстановлен и запущен."
  fi
elif [ -f /opt/etc/init.d/S80lighttpd ] && [ ! -x /opt/etc/init.d/S80lighttpd ]; then
  echo "[FSR] ВНИМАНИЕ: найден отключённый /opt/etc/init.d/S80lighttpd без отметки исходного состояния (возможно, от v0.1.0)."
  echo "      Если он нужен вам, включите его вручную: chmod +x /opt/etc/init.d/S80lighttpd && /opt/etc/init.d/S80lighttpd start"
fi

echo "[FSR] Удаляю файлы FSR..."
rm -f /opt/etc/init.d/S96fsr /opt/etc/ndm/netfilter.d/114-fsr-fw.sh /opt/bin/fsr
rm -rf /opt/share/fsr /opt/etc/fsr /tmp/fsr-run /tmp/fsr-src /tmp/fsr.log /tmp/fsr-lighttpd.log /tmp/fsr-last-selfcheck.json

echo "[FSR] Готово! FSR полностью удалён. Сторонние службы (D2K, AdGuard) не затронуты."
