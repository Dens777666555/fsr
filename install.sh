#!/bin/sh
# FSR (Free Smart / Clear Router) smart idempotent installer for Keenetic / Netcraze Entware
# Supports:
#   sh install.sh            (smart inventory: skip up-to-date, update outdated, install missing)
#   sh install.sh --adopt    (non-destructive adopt of already running S97usque + S99d2k + external DNS)
#   sh install.sh --dry-run  (read-only inventory & action plan simulation — changes NOTHING)
set -e
PATH=/opt/sbin:/opt/bin:/usr/sbin:/usr/bin:/sbin:/bin
export PATH

SRC_DIR="$(cd "$(dirname "$0")" && pwd)"
ADOPT=0
DRY_RUN=0
for arg in "$@"; do
  case "$arg" in
    --adopt) ADOPT=1 ;;
    --dry-run) DRY_RUN=1 ;;
    --help|-h)
      echo "Usage: $0 [--adopt] [--dry-run]"
      exit 0
      ;;
  esac
done

# Load local lib.sh for hardware & DNS discovery
. "$SRC_DIR/scripts/lib.sh"

echo "=============================================="
echo "  FSR v0.1 — Умный установщик (Keenetic/Entware)"
[ "$DRY_RUN" = "1" ] && echo "  РЕЖИМ: --dry-run (только опрос, без изменений)"
echo "=============================================="

# 1. Hardware & Entware inventory
HAS_OPKG=0
[ -x /opt/bin/opkg ] && HAS_OPKG=1
MODEL="$(fsr_detect_model)"
ARCH="$(fsr_detect_arch)"
RAM_MB="$(fsr_detect_ram_mb)"
PROFILE="$(fsr_detect_profile)"
GOMEM="$(fsr_profile_gomemlimit "$PROFILE")"
LAN_IP="$(fsr_detect_lan_ip br0)"
[ -n "$LAN_IP" ] || LAN_IP="192.168.1.1"
LAN_SUB="$(echo "$LAN_IP" | awk -F. '{print $1"."$2"."$3".0/24"}')"
OPT_FREE_MB="$(df -k /opt 2>/dev/null | awk 'NR==2 {printf "%d", int($4/1024)}' || echo 0)"

echo "[1/5] Железо: $MODEL | arch=$ARCH | RAM=${RAM_MB} МБ -> профиль $PROFILE (GOMEMLIMIT=${GOMEM}MiB)"
echo "      Сеть  : LAN=$LAN_IP ($LAN_SUB) | свободно в /opt: ${OPT_FREE_MB} МБ"

if [ "$HAS_OPKG" = "0" ]; then
  echo "[FSR] ОШИБКА: Entware (/opt/bin/opkg) не найден." >&2
  echo "Сначала включите OPKG (Entware) в веб-интерфейсе Keenetic/Netcraze." >&2
  exit 1
fi

# 2. Component inventory (read-only)
MISSING_PKGS=""
for pkg in lighttpd lighttpd-mod-cgi jq curl ca-bundle; do
  if ! opkg list-installed 2>/dev/null | grep -q "^$pkg "; then
    MISSING_PKGS="$MISSING_PKGS $pkg"
  fi
done

# D2K inventory
D2K_STATE="не установлен"
D2K_ACTION="пропустить (опционально для $PROFILE)"
if [ -x /opt/etc/init.d/S99d2k ]; then
  D2K_CUR="$(cat /opt/d2k/release-id 2>/dev/null | tr -d '\r\n' || echo 'установлен')"
  D2K_STATE="$D2K_CUR"
  D2K_ACTION="подхватить без изменений"
  if [ -r /opt/d2k/state/update.json ] && command -v jq >/dev/null 2>&1; then
    _dav="$(jq -r '.available // false' /opt/d2k/state/update.json 2>/dev/null || echo false)"
    [ "$_dav" = "true" ] && D2K_ACTION="обновить штатным d2k-update.sh (конфиг сохранится)"
  fi
fi

# usque inventory
USQ_STATE="не установлен"
USQ_ACTION="скачать $ARCH + зарегистрировать WARP + S97usque"
USQ_LATEST=""
if command -v curl >/dev/null 2>&1 && command -v jq >/dev/null 2>&1; then
  USQ_LATEST="$(curl -s -m 4 -H 'User-Agent: FSR-Installer' https://api.github.com/repos/Diniboy1123/usque/releases/latest 2>/dev/null | jq -r '.tag_name // ""' 2>/dev/null || echo '')"
fi
if [ -x /opt/sbin/usque ]; then
  USQ_CUR="$(/opt/sbin/usque version 2>/dev/null | awk 'NR==1 {print $NF; exit}' | tr -d '\r\n')"
  USQ_STATE="${USQ_CUR:-установлен}"
  if [ -n "$USQ_LATEST" ] && [ -n "$USQ_CUR" ] && [ "$USQ_CUR" != "$USQ_LATEST" ]; then
    USQ_ACTION="обновить бинарник $USQ_CUR -> $USQ_LATEST (config.json сохранится)"
  elif [ -x /opt/etc/init.d/S97usque ]; then
    USQ_ACTION="пропустить (актуален)"
  else
    USQ_ACTION="создать S97usque и маршруты table 199"
  fi
fi

# DNS / SmartDNS inventory
EXT_DNS="$(fsr_detect_ext_dns)"
SDNS_VER="$(opkg status smartdns 2>/dev/null | awk -F': ' '/^Version:/ {print $2; exit}')"
if [ -n "$EXT_DNS" ]; then
  DNS_STATE="внешний DNS ($EXT_DNS)"
  DNS_ACTION="подхватить в режиме external (AdGuard не трогаем)"
elif [ -n "$SDNS_VER" ]; then
  DNS_STATE="локальный SmartDNS $SDNS_VER"
  DNS_ACTION="подхватить локальный SmartDNS"
else
  DNS_STATE="системный NDM"
  DNS_ACTION="оставить в режиме standby (включается в панели)"
fi

# Auto-enable --adopt when live S97usque and S99d2k are already present
if [ "$ADOPT" = "0" ] && [ -x /opt/etc/init.d/S97usque ] && [ -x /opt/etc/init.d/S99d2k ]; then
  ADOPT=1
fi

echo ""
echo "[2/5] Сводка опроса роутера:"
echo "  • Зависимости : $([ -n "$MISSING_PKGS" ] && echo "доустановить:$MISSING_PKGS" || echo "все установлены (пропуск)")"
echo "  • D2K (DPI)   : $D2K_STATE  -->  $D2K_ACTION"
echo "  • usque (WARP): $USQ_STATE  -->  $USQ_ACTION"
echo "  • DNS/SmartDNS: $DNS_STATE  -->  $DNS_ACTION"
echo "  • Режим       : $([ "$ADOPT" = "1" ] && echo "бережный --adopt" || echo "полная установка")"
echo ""

if [ "$DRY_RUN" = "1" ]; then
  echo "[DRY-RUN] Проверка завершена успешно. Ни один файл и ни одна служба не изменены."
  exit 0
fi

# 3. Install missing Entware dependencies only
if [ -n "$MISSING_PKGS" ]; then
  echo "[3/5] Доустанавливаю недостающие пакеты:$MISSING_PKGS..."
  opkg update >/dev/null 2>&1 || true
  for pkg in $MISSING_PKGS; do
    opkg install "$pkg"
  done
else
  echo "[3/5] Все пакеты Entware уже установлены — пропускаю opkg install."
fi

# Disable default Entware S80lighttpd so only FSR's isolated LAN-only instance runs
if [ -x /opt/etc/init.d/S80lighttpd ]; then
  /opt/etc/init.d/S80lighttpd stop >/dev/null 2>&1 || true
  chmod -x /opt/etc/init.d/S80lighttpd 2>/dev/null || true
  echo "      Штатный S80lighttpd остановлен и отключён."
fi

# 4. Deploy FSR files & backup
echo "[4/5] Устанавливаю файлы FSR и сохраняю бэкап..."
mkdir -p /opt/etc/fsr/presets /opt/etc/fsr/backup /opt/share/fsr/scripts /opt/share/fsr/www/cgi-bin /opt/bin /opt/var/run

cp -f "$SRC_DIR/scripts/"*.sh /opt/share/fsr/scripts/
chmod +x /opt/share/fsr/scripts/*.sh
cp -f "$SRC_DIR/www/index.html" "$SRC_DIR/www/assets.js" "$SRC_DIR/www/manifest.json" "$SRC_DIR/www/favicon.svg" /opt/share/fsr/www/
cp -f "$SRC_DIR/www/cgi-bin/api.cgi" /opt/share/fsr/www/cgi-bin/api.cgi
chmod +x /opt/share/fsr/www/cgi-bin/api.cgi
cp -f "$SRC_DIR/etc/lighttpd.conf.template" /opt/etc/fsr/lighttpd.conf.template
cp -f "$SRC_DIR/etc/init.d/S96fsr" /opt/etc/init.d/S96fsr
chmod +x /opt/etc/init.d/S96fsr
cp -f "$SRC_DIR/bin/fsr" /opt/bin/fsr
chmod +x /opt/bin/fsr

if [ -d /opt/etc/ndm/netfilter.d ]; then
  cp -f "$SRC_DIR/etc/ndm/114-fsr-fw.sh" /opt/etc/ndm/netfilter.d/114-fsr-fw.sh
  chmod +x /opt/etc/ndm/netfilter.d/114-fsr-fw.sh
fi

for f in telegram.list youtube.list iptv.list exclude_clients.list custom.list; do
  if [ ! -f "/opt/etc/fsr/presets/$f" ] && [ -f "$SRC_DIR/etc/presets/$f" ]; then
    cp "$SRC_DIR/etc/presets/$f" "/opt/etc/fsr/presets/$f"
  fi
done

if [ ! -d /opt/etc/fsr/backup/initial ]; then
  fsr_backup_create initial "Исходное состояние до установки FSR" >/dev/null || true
else
  fsr_auto_checkpoint "Перед обновлением FSR"
fi

if [ ! -f /opt/etc/fsr/fsr.conf ]; then
  cp "$SRC_DIR/etc/fsr.conf.example" /opt/etc/fsr/fsr.conf
  fsr_set_conf PROFILE "$PROFILE"
  fsr_set_conf GOMEMLIMIT_MB "$GOMEM"
  fsr_set_conf LAN_SUBNET "$LAN_SUB"
  # On 128/256 MB routers route Telegram through WARP to save ~40 MB RAM (skip d2ktg)
  if [ "$PROFILE" = "lite" ] || [ "$PROFILE" = "standard" ]; then
    fsr_set_conf TG_BACKEND "usque"
    fsr_set_conf MOD_D2K "1"
  fi
fi

# 5. Apply smart adopt / install / update actions
echo "[5/5] Применяю конфигурацию компонентов..."
if [ -n "$EXT_DNS" ]; then
  fsr_set_conf SMARTDNS_MODE "external"
  fsr_set_conf EXTERNAL_DNS_IP "$EXT_DNS"
fi

if [ "$ADOPT" = "1" ]; then
  if [ "$PROFILE" = "full" ] && pidof d2ktg >/dev/null 2>&1; then
    fsr_set_conf TG_BACKEND "d2ktg"
  elif [ "$PROFILE" = "lite" ] || [ "$PROFILE" = "standard" ]; then
    fsr_set_conf TG_BACKEND "usque"
  fi
  if [ -f /opt/etc/usque/routes.sh ]; then
    excl_ip="$(awk -F'"' '/^TVBOX_IP=/ {print $2; exit}' /opt/etc/usque/routes.sh 2>/dev/null || true)"
    [ -z "$excl_ip" ] && excl_ip="$(ip rule show 2>/dev/null | awk '/^1490:/ {print $3; exit}')"
    if [ -n "$excl_ip" ] && ! grep -q "^$excl_ip$" /opt/etc/fsr/presets/exclude_clients.list 2>/dev/null; then
      printf '%s\n' "$excl_ip" >> /opt/etc/fsr/presets/exclude_clients.list
    fi
  fi
else
  if [ "$PROFILE" = "lite" ]; then
    modprobe zram 2>/dev/null || true
  fi

  # Install or upgrade usque binary while preserving config.json
  NEED_USQ=0
  [ ! -x /opt/sbin/usque ] && NEED_USQ=1
  if [ -n "$USQ_LATEST" ] && [ -n "${USQ_CUR:-}" ] && [ "$USQ_CUR" != "$USQ_LATEST" ]; then
    NEED_USQ=1
  fi
  if [ "$NEED_USQ" = "1" ]; then
    echo "      Загружаю Diniboy1123/usque ($ARCH)..."
    USQUE_URL="$(curl -fsSL https://api.github.com/repos/Diniboy1123/usque/releases/latest \
      | jq -r --arg a "$ARCH" '.assets[] | select(.name | endswith("_linux_" + $a + ".zip") or endswith("_linux_" + $a + ".tar.gz")) | .browser_download_url' | head -n 1 || true)"
    if [ -n "$USQUE_URL" ]; then
      if ! command -v unzip >/dev/null 2>&1; then
        opkg install unzip >/dev/null 2>&1 || true
      fi
      TMP_U="/tmp/usque-dl.$$"
      mkdir -p "$TMP_U"
      curl -fsSL "$USQUE_URL" -o "$TMP_U/usque.pkg"
      case "$USQUE_URL" in
        *.zip) (cd "$TMP_U" && unzip -oq usque.pkg) ;;
        *.tar.gz|*.tgz) tar -xzf "$TMP_U/usque.pkg" -C "$TMP_U" ;;
      esac
      find "$TMP_U" -type f -name usque -exec cp -f {} /opt/sbin/usque \;
      chmod +x /opt/sbin/usque
      rm -rf "$TMP_U"
      mkdir -p /opt/etc/usque
      if [ ! -f /opt/etc/usque/config.json ]; then
        echo "      Регистрирую бесплатный профиль Cloudflare WARP MASQUE..."
        (cd /opt/etc/usque && /opt/sbin/usque register >/tmp/fsr-usque-reg.log 2>&1 || true)
      fi
    fi
  fi

  if [ ! -x /opt/etc/init.d/S97usque ]; then
    cat > /opt/etc/usque/on-connect.sh <<'EOF'
#!/bin/sh
/opt/share/fsr/scripts/routes-sync.sh up >/dev/null 2>&1 || true
EOF
    cat > /opt/etc/usque/on-disconnect.sh <<'EOF'
#!/bin/sh
/opt/share/fsr/scripts/routes-sync.sh down >/dev/null 2>&1 || true
EOF
    chmod +x /opt/etc/usque/on-connect.sh /opt/etc/usque/on-disconnect.sh
    cat > /opt/etc/init.d/S97usque <<EOF
#!/bin/sh
PATH=/opt/sbin:/opt/bin:/usr/sbin:/usr/bin:/sbin:/bin
export PATH
export GOMEMLIMIT=${GOMEM}MiB
PIDFILE=/opt/var/run/usque.pid
BIN=/opt/sbin/usque
CFG=/opt/etc/usque/config.json
LOG=/tmp/usque.log
case "\$1" in
  start)
    [ -f "\$PIDFILE" ] && kill -0 "\$(cat "\$PIDFILE")" 2>/dev/null && exit 0
    _tr="auto"
    [ -r /opt/etc/fsr/fsr.conf ] && _tr="\$(awk -F= '/^USQUE_TRANSPORT=/{gsub(/"/,"",\$2); print \$2; exit}' /opt/etc/fsr/fsr.conf)"
    _extra=""
    if [ "\$_tr" = "h2" ] || { [ "\$_tr" = "auto" ] && [ "\$(cat /tmp/fsr-usque-mode 2>/dev/null || echo h3)" = "h2" ]; }; then
      _extra="--http2"
    fi
    nohup "\$BIN" -c "\$CFG" nativetun -n usque0 -S --always-reconnect \$_extra \\
      --on-connect /opt/etc/usque/on-connect.sh \\
      --on-disconnect /opt/etc/usque/on-disconnect.sh >"\$LOG" 2>&1 &
    echo \$! > "\$PIDFILE"
    ;;
  stop)
    /opt/share/fsr/scripts/routes-sync.sh down >/dev/null 2>&1 || true
    [ -f "\$PIDFILE" ] && kill "\$(cat "\$PIDFILE")" 2>/dev/null || true
    rm -f "\$PIDFILE"
    ;;
  restart) "\$0" stop; sleep 1; "\$0" start ;;
  status)
    if [ -f "\$PIDFILE" ] && kill -0 "\$(cat "\$PIDFILE")" 2>/dev/null; then
      echo "running pid=\$(cat "\$PIDFILE")"
    else
      echo "stopped"
    fi
    ;;
  *) echo "Usage: \$0 {start|stop|restart|status}"; exit 1 ;;
esac
EOF
    chmod +x /opt/etc/init.d/S97usque
    [ -f /opt/etc/usque/config.json ] && /opt/etc/init.d/S97usque start || true
  fi
fi

/opt/etc/init.d/S96fsr restart

echo ""
echo "=============================================="
echo "  FSR v0.1 успешно установлен и запущен!"
echo "  Панель (ПК и телефон): http://$LAN_IP:8095"
echo "  CLI управление       : fsr status | selfcheck | backup | rollback"
echo "=============================================="
