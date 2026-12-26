#!/bin/sh
# FSR (Free Smart Router) hardened idempotent installer v0.2.8 for Keenetic / Netcraze Entware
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
ALLOW_UNVERIFIED=0
for arg in "$@"; do
  case "$arg" in
    --adopt) ADOPT=1 ;;
    --dry-run) DRY_RUN=1 ;;
    --allow-unverified) ALLOW_UNVERIFIED=1 ;;
    --help|-h)
      echo "Usage: $0 [--adopt] [--dry-run] [--allow-unverified]"
      exit 0
      ;;
  esac
done

. "$SRC_DIR/scripts/lib.sh"

echo "=============================================="
echo "  FSR v0.2.8 — Умный установщик (Keenetic/Entware)"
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
LAN_SUB="$(fsr_detect_lan_subnet br0)"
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

D2K_STATE="не установлен"
D2K_ACTION="пропустить (опционально; ставится отдельно при желании)"
if [ -x /opt/etc/init.d/S99d2k ]; then
  D2K_CUR="$(cat /opt/d2k/release-id 2>/dev/null | tr -d '\r\n' || echo 'установлен')"
  D2K_STATE="$D2K_CUR"
  D2K_ACTION="подхватить без изменений"
  if [ -r /opt/d2k/state/update.json ] && command -v jq >/dev/null 2>&1; then
    _dav="$(jq -r '.available // false' /opt/d2k/state/update.json 2>/dev/null || echo false)"
    [ "$_dav" = "true" ] && D2K_ACTION="обновить штатным d2k-update.sh (конфиг сохранится)"
  fi
fi

USQ_STATE="не установлен"
USQ_ACTION="скачать $ARCH (с проверкой SHA-256) + WARP + S97usque"
USQ_LATEST=""
if command -v curl >/dev/null 2>&1 && command -v jq >/dev/null 2>&1; then
  USQ_LATEST="$(curl -s -m 4 -H 'User-Agent: FSR-Installer' https://api.github.com/repos/Diniboy1123/usque/releases/latest 2>/dev/null | jq -r '.tag_name // ""' 2>/dev/null || echo '')"
fi
if [ -x /opt/sbin/usque ]; then
  USQ_CUR="$(/opt/sbin/usque version 2>/dev/null | awk 'NR==1 {print $NF; exit}' | tr -d '\r\n')"
  USQ_STATE="${USQ_CUR:-установлен}"
  if [ -n "$USQ_LATEST" ] && [ -n "$USQ_CUR" ] && [ "$USQ_CUR" != "$USQ_LATEST" ]; then
    USQ_ACTION="обновить бинарник $USQ_CUR -> $USQ_LATEST (SHA-256, config.json сохранится)"
  elif [ -x /opt/etc/init.d/S97usque ]; then
    USQ_ACTION="пропустить (актуален)"
  else
    USQ_ACTION="создать S97usque и маршруты table 199"
  fi
fi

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
  DNS_ACTION="оставить в режиме standby"
fi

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

# Pre-flight route table conflict check BEFORE creating any config or files!
CHOSEN_RT=199
if [ ! -f /opt/etc/fsr/fsr.conf ]; then
  _rt=199
  _rt_found=0
  while [ "$_rt" -ge 190 ]; do
    _rdef="$(ip route show table "$_rt" 2>/dev/null || true)"
    if [ -z "$_rdef" ] || printf '%s' "$_rdef" | grep -q 'usque0'; then
      _rt_found=1
      CHOSEN_RT="$_rt"
      break
    fi
    _rt=$((_rt - 1))
  done
  if [ "$_rt_found" = "0" ]; then
    echo "[FSR] ОШИБКА: все таблицы маршрутов 190-199 заняты сторонними правилами. Освободите одну из них; установка остановлена до изменения файлов." >&2
    exit 1
  fi
fi

# 3. Create initial backup BEFORE touching any system state!
mkdir -p /opt/etc/fsr/presets /opt/etc/fsr/backup /opt/share/fsr/scripts /opt/share/fsr/www/cgi-bin /opt/bin /opt/var/run
if [ ! -d /opt/etc/fsr/backup/initial ]; then
  fsr_backup_create initial "Исходное состояние до установки FSR" >/dev/null || true
else
  fsr_auto_checkpoint "Перед обновлением FSR" >/dev/null || true
fi

if [ -n "$MISSING_PKGS" ]; then
  echo "[3/5] Доустанавливаю недостающие пакеты:$MISSING_PKGS..."
  opkg update >/dev/null 2>&1 || true
  for pkg in $MISSING_PKGS; do
    opkg install "$pkg"
  done
else
  echo "[3/5] Все пакеты Entware уже установлены — пропускаю opkg install."
fi

# Never disable existing S80lighttpd — FSR runs its own isolated lighttpd on $FSR_PORT
if netstat -tuln 2>/dev/null | grep -q ":${FSR_PORT:-8095} "; then
  echo "[FSR] ВНИМАНИЕ: порт ${FSR_PORT:-8095} уже занят другим сервисом; проверьте FSR_PORT в /opt/etc/fsr/fsr.conf"
fi

# 4. Deploy FSR files
echo "[4/5] Устанавливаю файлы FSR..."
cp -f "$SRC_DIR/scripts/"*.sh /opt/share/fsr/scripts/
chmod +x /opt/share/fsr/scripts/*.sh
cp -f "$SRC_DIR/www/index.html" "$SRC_DIR/www/assets.js" "$SRC_DIR/www/i18n.js" "$SRC_DIR/www/manifest.json" "$SRC_DIR/www/favicon.svg" /opt/share/fsr/www/
cp -f "$SRC_DIR/www/cgi-bin/api.cgi" /opt/share/fsr/www/cgi-bin/api.cgi
chmod +x /opt/share/fsr/www/cgi-bin/api.cgi
cp -f "$SRC_DIR/etc/lighttpd.conf.template" /opt/etc/fsr/lighttpd.conf.template
cp -f "$SRC_DIR/etc/init.d/S96fsr" /opt/etc/init.d/S96fsr
chmod +x /opt/etc/init.d/S96fsr
cp -f "$SRC_DIR/bin/fsr" /opt/bin/fsr
chmod +x /opt/bin/fsr
[ -f "$SRC_DIR/uninstall.sh" ] && cp -f "$SRC_DIR/uninstall.sh" /opt/share/fsr/uninstall.sh && chmod +x /opt/share/fsr/uninstall.sh

if [ -d /opt/etc/ndm/netfilter.d ]; then
  cp -f "$SRC_DIR/etc/ndm/114-fsr-fw.sh" /opt/etc/ndm/netfilter.d/114-fsr-fw.sh
  chmod +x /opt/etc/ndm/netfilter.d/114-fsr-fw.sh
fi

for f in telegram.list youtube.list iptv.list exclude_clients.list custom.list; do
  if [ ! -f "/opt/etc/fsr/presets/$f" ] && [ -f "$SRC_DIR/etc/presets/$f" ]; then
    cp "$SRC_DIR/etc/presets/$f" "/opt/etc/fsr/presets/$f"
  fi
done

if [ ! -f /opt/etc/fsr/fsr.conf ]; then
  cp "$SRC_DIR/etc/fsr.conf.example" /opt/etc/fsr/fsr.conf
  chmod 600 /opt/etc/fsr/fsr.conf 2>/dev/null || true
  fsr_set_conf PROFILE "$PROFILE"
  fsr_set_conf GOMEMLIMIT_MB "$GOMEM"
  fsr_set_conf LAN_SUBNET "$LAN_SUB"
  fsr_set_conf SMARTDNS_PORT "5354"
  fsr_set_conf ROUTE_TABLE "$CHOSEN_RT"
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
    if [ -n "$excl_ip" ] && ! grep -Fqx "$excl_ip" /opt/etc/fsr/presets/exclude_clients.list 2>/dev/null; then
      printf '%s\n' "$excl_ip" >> /opt/etc/fsr/presets/exclude_clients.list
    fi
  fi
else
  if [ "$PROFILE" = "lite" ]; then
    modprobe zram 2>/dev/null || true
  fi

  NEED_USQ=0
  [ ! -x /opt/sbin/usque ] && NEED_USQ=1
  if [ -n "$USQ_LATEST" ] && [ -n "${USQ_CUR:-}" ] && [ "$USQ_CUR" != "$USQ_LATEST" ]; then
    NEED_USQ=1
  fi
  if [ "$NEED_USQ" = "1" ]; then
    USQ_API_URL="https://api.github.com/repos/Diniboy1123/usque/releases/latest"
    [ -n "${USQUE_VERSION:-}" ] && USQ_API_URL="https://api.github.com/repos/Diniboy1123/usque/releases/tags/${USQUE_VERSION}"
    echo "      Загружаю Diniboy1123/usque ($ARCH) с обязательной проверкой SHA-256..."
    REL_JSON="$(curl -fsSL -H 'User-Agent: FSR-Installer' "$USQ_API_URL" 2>/dev/null || true)"
    USQUE_NAME="$(printf '%s' "$REL_JSON" | jq -r --arg a "$ARCH" '.assets[] | select(.name | endswith("_linux_" + $a + ".zip")) | .name' | head -n 1 || true)"
    USQUE_URL="$(printf '%s' "$REL_JSON" | jq -r --arg n "$USQUE_NAME" '.assets[] | select(.name == $n) | .browser_download_url' | head -n 1 || true)"
    SUMS_URL="$(printf '%s' "$REL_JSON" | jq -r '.assets[] | select(.name == "checksums.txt") | .browser_download_url' | head -n 1 || true)"

    if [ -n "$USQUE_URL" ] && [ -n "$USQUE_NAME" ]; then
      if ! command -v unzip >/dev/null 2>&1; then
        opkg install unzip >/dev/null 2>&1 || true
      fi
      fsr_ensure_run_dir
      TMP_U="$(mktemp -d "$FSR_RUN/usque-dl.XXXXXX" 2>/dev/null || printf '%s/usque-dl.%s' "$FSR_RUN" "$$")"
      mkdir -p "$TMP_U"
      chmod 700 "$TMP_U"
      curl -fsSL "$USQUE_URL" -o "$TMP_U/$USQUE_NAME"

      # Fail-closed SHA-256 verification against official release checksums.txt
      SHA_OK=0
      if [ -n "$SUMS_URL" ] && command -v sha256sum >/dev/null 2>&1; then
        if curl -fsSL "$SUMS_URL" -o "$TMP_U/checksums.txt" 2>/dev/null; then
          EXP_SHA="$(awk -v fn="$USQUE_NAME" '$2 == fn || $2 == "*" fn { print $1; exit }' "$TMP_U/checksums.txt")"
          ACT_SHA="$(sha256sum "$TMP_U/$USQUE_NAME" | awk '{print $1}')"
          if [ -n "$EXP_SHA" ] && [ "$EXP_SHA" = "$ACT_SHA" ]; then
            echo "      SHA-256 подтверждён ($ACT_SHA)."
            SHA_OK=1
          else
            echo "[FSR] ОШИБКА: SHA-256 не совпал для $USQUE_NAME (ожидалось ${EXP_SHA:-пусто}, получено $ACT_SHA)!" >&2
          fi
        else
          echo "[FSR] ОШИБКА: не удалось скачать checksums.txt для проверки $USQUE_NAME!" >&2
        fi
      else
        echo "[FSR] ОШИБКА: checksums.txt или sha256sum недоступны — установка usque остановлена (используйте --allow-unverified для принудительного обхода)." >&2
      fi
      if [ "$SHA_OK" = "0" ] && [ "$ALLOW_UNVERIFIED" = "1" ]; then
        echo "[FSR] ВНИМАНИЕ: проверка SHA-256 пропущена по явному флагу --allow-unverified."
        SHA_OK=1
      fi

      if [ "$SHA_OK" = "1" ]; then
        # Zip-slip guard: extract ONLY the single 'usque' binary after checking archive entries
        if unzip -Z1 "$TMP_U/$USQUE_NAME" 2>/dev/null | grep -qE '(^/|^\.\./|/\.\./)'; then
          echo "[FSR] ОШИБКА: обнаружены небезопасные пути в архиве $USQUE_NAME!" >&2
        else
          (cd "$TMP_U" && unzip -oq "$USQUE_NAME" usque 2>/dev/null || unzip -oq "$USQUE_NAME")
          if [ -f "$TMP_U/usque" ]; then
            cp -f "$TMP_U/usque" /opt/sbin/usque
            chmod +x /opt/sbin/usque
          fi
        fi
      fi
      rm -rf "$TMP_U"

      mkdir -p /opt/etc/usque
      chmod 700 /opt/etc/usque 2>/dev/null || true
      if [ -x /opt/sbin/usque ] && [ ! -f /opt/etc/usque/config.json ]; then
        echo "      Регистрирую бесплатный профиль Cloudflare WARP MASQUE (до 25 сек)..."
        (
          cd /opt/etc/usque || exit 1
          /opt/sbin/usque register -a </dev/null >"$FSR_RUN/usque-reg.log" 2>&1 &
          _rpid=$!
          _w=0
          while kill -0 "$_rpid" 2>/dev/null && [ "$_w" -lt 25 ]; do
            sleep 1
            _w=$((_w + 1))
          done
          if kill -0 "$_rpid" 2>/dev/null; then
            kill "$_rpid" 2>/dev/null || true
            sleep 1
            kill -9 "$_rpid" 2>/dev/null || true
          fi
          wait "$_rpid" 2>/dev/null || true
        )
        if [ -f /opt/etc/usque/config.json ]; then
          chmod 600 /opt/etc/usque/config.json 2>/dev/null || true
          echo "      Профиль WARP успешно зарегистрирован."
        else
          echo "      ВНИМАНИЕ: не удалось зарегистрировать WARP (см. $FSR_RUN/usque-reg.log). Продолжаю установку панели..."
        fi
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
    if [ "\$_tr" = "h2" ] || { [ "\$_tr" = "auto" ] && [ "\$(cat /tmp/fsr-run/usque-mode 2>/dev/null || echo h3)" = "h2" ]; }; then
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
echo "  FSR v0.2 успешно установлен и запущен!"
echo "  Панель (ПК и телефон): http://$LAN_IP:8095"
echo "  CLI управление       : fsr status | selfcheck | backup | rollback"
echo "  Полное удаление      : sh /opt/share/fsr/uninstall.sh"
echo "=============================================="
