#!/bin/sh
# FSR (Free Smart Router) — Keenetic / Netcraze Entware and OpenWrt 23/24
# Supports:
#   sh install.sh            (smart inventory: skip up-to-date, update outdated, install missing)
#   sh install.sh --adopt    (use an existing tunnel, leave its binary and service alone)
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

FSR_LIB="$SRC_DIR/scripts/lib.sh"
. "$FSR_LIB"
die() { echo "[FSR] $*" >&2; exit 1; }
# A verified, panel-only update must preserve the existing tunnel owner and
# DNS settings. The updater holds its lock and already took the checkpoint.
EXPLICIT_ADOPT="$ADOPT"
PANEL_UPDATE=0
if [ "${FSR_SELF_UPDATE:-0}" = 1 ]; then
  # 0.3.1 invokes this installer under the legacy lock during its own upgrade.
  [ "$ADOPT" = 1 ] && [ -s "$FSR_CONF" ] &&
    { [ -d "$FSR_RUN/update.lock" ] || [ -d "$FSR_RUN/updater.lock" ]; } ||
    die "Обновление панели требует действующей установки FSR и блокировки обновления."
  PANEL_UPDATE=1
fi

echo "=============================================="
echo "  FSR — $FSR_PLATFORM"
[ "$DRY_RUN" = "1" ] && echo "  РЕЖИМ: --dry-run (только опрос, без изменений)"
echo "=============================================="

[ "$FSR_PLATFORM" != unknown ] || die "Нужен OpenWrt 23/24 или Entware (/opt/bin/opkg)."
MODEL="$(fsr_detect_model)"
ARCH="$(fsr_detect_arch)"
RAM_MB="$(fsr_detect_ram_mb)"
PROFILE="$(fsr_detect_profile)"
GOMEM="$(fsr_profile_gomemlimit "$PROFILE")"
LAN_IFACE="$(fsr_detect_lan_iface)"
LAN_IP="$(fsr_detect_lan_ip "$LAN_IFACE")"
LAN_SUB="$(fsr_detect_lan_subnet "$LAN_IFACE")"
EXT_DNS="$(fsr_detect_ext_dns)"
MISSING_PKGS=""
USQ_LATEST=""
echo "[1/5] $MODEL | arch=$ARCH | RAM=${RAM_MB} МБ | $PROFILE (GOMEMLIMIT=${GOMEM}MiB)"

install_deps() {
  [ -n "$MISSING_PKGS" ] || return 0
  echo "[3/5] Устанавливаю:$MISSING_PKGS"
  opkg update >/dev/null 2>&1 || true
  for pkg in $MISSING_PKGS; do
    opkg install "$pkg"
  done
}

inventory_openwrt() {
  [ -r /etc/rc.common ] && [ -r /lib/functions/procd.sh ] || die "Не найден procd."
  command -v nft >/dev/null 2>&1 || die "Не найден nft (требуется fw4)."
  command -v opkg >/dev/null 2>&1 || die "Не найден opkg."
  fsr_valid_ipv4_or_cidr "$LAN_IP" && [ "$LAN_IP" != 0.0.0.0 ] || die "Нет LAN IPv4 на $LAN_IFACE."
  for _dest in "$FSR_INIT" "$FSR_BIN/fsr" "$FSR_SHARE" "$FSR_ETC"; do
    [ ! -L "$_dest" ] || die "Символическая ссылка на месте установки: $_dest"
    if [ -e "$_dest" ] && ! grep -qx 'FSR OpenWrt' "$FSR_SHARE/.installed" 2>/dev/null; then
      die "Путь уже занят: $_dest"
    fi
  done
  if [ ! -f "$FSR_SHARE/.installed" ]; then
    if nft list table inet fsr_masque >/dev/null 2>&1; then
      die "Таблица inet fsr_masque уже занята."
    fi
    if [ "$ADOPT" = 0 ] && ip link show usque0 >/dev/null 2>&1; then
      die "usque0 уже существует. Для внешнего туннеля используйте --adopt."
    fi
  elif [ -f "$FSR_ETC/adopt" ]; then
    ADOPT=1
  fi
  for pkg in curl jq uhttpd; do
    command -v "$pkg" >/dev/null 2>&1 || MISSING_PKGS="$MISSING_PKGS $pkg"
  done
  [ -s /etc/ssl/certs/ca-certificates.crt ] || MISSING_PKGS="$MISSING_PKGS ca-bundle"
  ip rule show >/dev/null 2>&1 || MISSING_PKGS="$MISSING_PKGS ip-full"
  if [ "$ADOPT" = 0 ]; then
    [ -c /dev/net/tun ] || MISSING_PKGS="$MISSING_PKGS kmod-tun"
    command -v unzip >/dev/null 2>&1 || MISSING_PKGS="$MISSING_PKGS unzip"
  fi
  echo "[2/5] LAN=$LAN_IFACE $LAN_IP ($LAN_SUB) | DNS=${EXT_DNS:-system} | procd + uhttpd + nftables"
  echo "      --adopt=$ADOPT | Пакеты:${MISSING_PKGS:- нет недостающих}"
  if [ "$DRY_RUN" = 0 ]; then
    install_deps
    ip rule show >/dev/null 2>&1 || die "Нужен ip с поддержкой ip rule."
  fi
}

inventory_entware() {
  [ -n "$LAN_IP" ] || LAN_IP="192.168.1.1"
  OPT_FREE_MB="$(df -k /opt 2>/dev/null | awk 'NR==2 {printf "%d", int($4/1024)}' || echo 0)"
  echo "      LAN=$LAN_IP ($LAN_SUB) | свободно в /opt: ${OPT_FREE_MB} МБ"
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
  fi

  USQ_STATE="не установлен"
  USQ_ACTION="скачать $ARCH (с проверкой SHA-256) + WARP + S97usque"
  if command -v curl >/dev/null 2>&1 && command -v jq >/dev/null 2>&1; then
    USQ_LATEST="$(curl -q -s --proto '=https' --proto-redir '=https' -m 4 -H 'User-Agent: FSR-Installer' https://api.github.com/repos/Diniboy1123/usque/releases/latest 2>/dev/null | jq -r '.tag_name // ""' 2>/dev/null || echo '')"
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
}

if [ "$FSR_PLATFORM" = openwrt ]; then
  inventory_openwrt
elif [ "$PANEL_UPDATE" != 1 ]; then
  inventory_entware
fi

if [ "$DRY_RUN" = "1" ]; then
  echo "[DRY-RUN] Проверка завершена успешно. Ни один файл и ни одна служба не изменены."
  exit 0
fi

# Pre-flight route table conflict check BEFORE creating any config or files!
NEW_CONF=0
if [ ! -f "$FSR_CONF" ]; then
  NEW_CONF=1
  CHOSEN_RT="$(fsr_choose_route_table)" || die "Не удалось найти свободную таблицу маршрутов в диапазоне 190–199."
  echo "[FSR] Таблица маршрутизации: $CHOSEN_RT"
fi

# 3. Create initial backup BEFORE touching any system state!
mkdir -p "$FSR_PRESETS" "$FSR_BACKUP" "$FSR_SCRIPTS" "$FSR_WWW/cgi-bin" "$FSR_BIN"
if [ "$FSR_PLATFORM" = openwrt ]; then
  chmod 700 "$FSR_ETC"
  printf 'FSR OpenWrt\n' > "$FSR_SHARE/.installed"
else
  mkdir -p /opt/var/run
fi
if [ "$PANEL_UPDATE" = 0 ]; then
  if [ ! -d "$FSR_BACKUP/initial" ]; then
    fsr_backup_create initial "Исходное состояние до установки FSR" >/dev/null || true
  else
    fsr_auto_checkpoint "Перед обновлением FSR" >/dev/null || true
  fi
fi

if [ "$FSR_PLATFORM" != openwrt ]; then
  install_deps
  if netstat -tuln 2>/dev/null | grep -q ":${FSR_PORT:-8095} "; then
    echo "[FSR] ВНИМАНИЕ: порт ${FSR_PORT:-8095} занят, проверьте FSR_PORT в $FSR_CONF"
  fi
fi

# 4. Deploy FSR files
echo "[4/5] Устанавливаю файлы FSR..."
cp -f "$SRC_DIR/scripts/"*.sh "$FSR_SCRIPTS/"
chmod 755 "$FSR_SCRIPTS/"*.sh
[ -x "$FSR_SCRIPTS/updater.sh" ] || die "Скрипт updater.sh не установлен."
cp -f "$SRC_DIR/www/index.html" "$SRC_DIR/www/assets.js" "$SRC_DIR/www/i18n.js" "$SRC_DIR/www/manifest.json" "$SRC_DIR/www/favicon.svg" "$FSR_WWW/"
cp -f "$SRC_DIR/www/cgi-bin/api.cgi" "$FSR_WWW/cgi-bin/api.cgi"
chmod 755 "$FSR_WWW/cgi-bin/api.cgi"
if [ "$FSR_PLATFORM" = openwrt ]; then
  cp -f "$SRC_DIR/etc/init.d/fsr.openwrt" "$FSR_INIT"
else
  cp -f "$SRC_DIR/etc/lighttpd.conf.template" "$FSR_ETC/lighttpd.conf.template"
  cp -f "$SRC_DIR/etc/init.d/S96fsr" "$FSR_INIT"
  if [ -d /opt/etc/ndm/netfilter.d ]; then
    cp -f "$SRC_DIR/etc/ndm/114-fsr-fw.sh" /opt/etc/ndm/netfilter.d/114-fsr-fw.sh
    chmod +x /opt/etc/ndm/netfilter.d/114-fsr-fw.sh
  fi
fi
cp -f "$SRC_DIR/bin/fsr" "$FSR_BIN/fsr"
cp -f "$SRC_DIR/uninstall.sh" "$FSR_SHARE/uninstall.sh"
chmod 755 "$FSR_INIT" "$FSR_BIN/fsr" "$FSR_SHARE/uninstall.sh"

for f in telegram.list youtube.list iptv.list exclude_clients.list custom.list; do
  if [ ! -f "$FSR_PRESETS/$f" ] && [ -f "$SRC_DIR/etc/presets/$f" ]; then
    cp "$SRC_DIR/etc/presets/$f" "$FSR_PRESETS/$f"
  fi
done

if [ ! -f "$FSR_CONF" ]; then
  cp "$SRC_DIR/etc/fsr.conf.example" "$FSR_CONF"
  chmod 600 "$FSR_CONF"
  fsr_set_conf PROFILE "$PROFILE"
  fsr_set_conf GOMEMLIMIT_MB "$GOMEM"
  fsr_set_conf LAN_IFACE "$LAN_IFACE"
  fsr_set_conf LAN_SUBNET "$LAN_SUB"
  fsr_set_conf SMARTDNS_PORT "5354"
  fsr_set_conf ROUTE_TABLE "$CHOSEN_RT"
  if [ "$FSR_PLATFORM" = openwrt ]; then
    fsr_set_conf MOD_D2K 0
    fsr_set_conf USQUE_TRANSPORT auto
  elif [ "$PROFILE" = lite ] || [ "$PROFILE" = standard ]; then
    fsr_set_conf TG_BACKEND usque
    fsr_set_conf MOD_D2K 1
  fi
  fsr_load_conf
  if [ "$ROUTE_TABLE" != "$CHOSEN_RT" ]; then
    die "Не удалось сохранить номер таблицы $CHOSEN_RT в $FSR_CONF."
  fi
fi

echo "[5/5] Применяю конфигурацию компонентов..."
if [ "$PANEL_UPDATE" = 0 ] && [ -n "$EXT_DNS" ] && { [ "$FSR_PLATFORM" != openwrt ] || [ "$NEW_CONF" = 1 ]; }; then
  fsr_set_conf SMARTDNS_MODE "external"
  fsr_set_conf EXTERNAL_DNS_IP "$EXT_DNS"
fi

install_usque() {
  NEED_USQ=0
  [ ! -x "$FSR_USQUE_BIN" ] && NEED_USQ=1
  if [ -n "$USQ_LATEST" ] && [ -n "${USQ_CUR:-}" ] && [ "$USQ_CUR" != "$USQ_LATEST" ]; then
    NEED_USQ=1
  fi
  if [ "$NEED_USQ" = "1" ]; then
    USQ_API_URL="https://api.github.com/repos/Diniboy1123/usque/releases/latest"
    [ -n "${USQUE_VERSION:-}" ] && USQ_API_URL="https://api.github.com/repos/Diniboy1123/usque/releases/tags/${USQUE_VERSION}"
    echo "      Загружаю Diniboy1123/usque ($ARCH) с обязательной проверкой SHA-256..."
    REL_JSON="$(curl -q -fsSL --proto '=https' --proto-redir '=https' -H 'User-Agent: FSR-Installer' "$USQ_API_URL" 2>/dev/null || true)"
    USQUE_NAME="$(printf '%s' "$REL_JSON" | jq -r --arg a "$ARCH" '.assets[] | select(.name | endswith("_linux_" + $a + ".zip")) | .name' | head -n 1 || true)"
    USQUE_URL="$(printf '%s' "$REL_JSON" | jq -r --arg n "$USQUE_NAME" '.assets[] | select(.name == $n) | .browser_download_url' | head -n 1 || true)"
    SUMS_URL="$(printf '%s' "$REL_JSON" | jq -r '.assets[] | select(.name == "checksums.txt") | .browser_download_url' | head -n 1 || true)"

    case "$USQUE_NAME" in *[!A-Za-z0-9._-]*) die "Недопустимое имя файла usque." ;; esac
    if [ -n "$USQUE_URL" ] && [ -n "$USQUE_NAME" ]; then
      if ! command -v unzip >/dev/null 2>&1; then
        opkg install unzip >/dev/null 2>&1 || true
      fi
      fsr_ensure_run_dir
      TMP_U="$(mktemp -d "$FSR_RUN/usque-dl.XXXXXX" 2>/dev/null || printf '%s/usque-dl.%s' "$FSR_RUN" "$$")"
      mkdir -p "$TMP_U"
      chmod 700 "$TMP_U"
      curl -q -fsSL --proto '=https' --proto-redir '=https' "$USQUE_URL" -o "$TMP_U/$USQUE_NAME"

      # Fail-closed SHA-256 verification against official release checksums.txt
      SHA_OK=0
      if [ -n "$SUMS_URL" ] && command -v sha256sum >/dev/null 2>&1; then
        if curl -q -fsSL --proto '=https' --proto-redir '=https' "$SUMS_URL" -o "$TMP_U/checksums.txt" 2>/dev/null; then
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
        # Extract only the named executable, even on BusyBox unzip without -Z.
        if unzip -p "$TMP_U/$USQUE_NAME" usque > "$TMP_U/usque" && [ -s "$TMP_U/usque" ]; then
          cp "$TMP_U/usque" "$FSR_USQUE_BIN.new"
          chmod 755 "$FSR_USQUE_BIN.new"
          mv -f "$FSR_USQUE_BIN.new" "$FSR_USQUE_BIN"
          # Reusing a pre-existing executable never transfers ownership.
          if [ "$FSR_PLATFORM" = keenetic_entware ]; then
            _owner="$(mktemp "$FSR_ETC/usque.owned.XXXXXX")"
            printf 'Managed by FSR\n' > "$_owner"
            mv -f "$_owner" "$FSR_ETC/usque.owned"
          fi
        fi
      fi
      rm -rf "$TMP_U"
    fi
  fi
  [ -x "$FSR_USQUE_BIN" ] || die "Нет проверенного usque для $ARCH. Для внешнего туннеля используйте --adopt."
  fsr_ensure_run_dir
  mkdir -p "$FSR_USQUE_DIR"
  chmod 700 "$FSR_USQUE_DIR" 2>/dev/null || true
  if [ -x "$FSR_USQUE_BIN" ] && [ ! -f "$FSR_USQUE_DIR/config.json" ]; then
    echo "      Регистрирую бесплатный профиль Cloudflare WARP MASQUE (до 25 сек)..."
    (
      umask 077
      cd "$FSR_USQUE_DIR" || exit 1
      "$FSR_USQUE_BIN" register -a </dev/null >"$FSR_RUN/usque-reg.log" 2>&1 &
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
    if [ -f "$FSR_USQUE_DIR/config.json" ]; then
      chmod 600 "$FSR_USQUE_DIR/config.json" 2>/dev/null || true
      echo "      Профиль WARP успешно зарегистрирован."
    else
      echo "      ВНИМАНИЕ: не удалось зарегистрировать WARP (см. $FSR_RUN/usque-reg.log). Продолжаю установку панели..."
    fi
  fi
}

if [ "$PANEL_UPDATE" = 1 ]; then
  echo "      Сохраняю настройки сети и управление внешними службами."
elif [ "$FSR_PLATFORM" = openwrt ]; then
  if [ "$ADOPT" = 1 ]; then
    : > "$FSR_ETC/adopt"
  else
    mkdir -p "$FSR_SHARE/bin"
    install_usque
    for _hook in connect disconnect; do
      _action=up
      [ "$_hook" != disconnect ] || _action=down
      printf '#!/bin/sh\nexec "%s/routes-sync.sh" %s\n' "$FSR_SCRIPTS" "$_action" > "$FSR_USQUE_DIR/on-$_hook.sh"
      chmod 700 "$FSR_USQUE_DIR/on-$_hook.sh"
    done
  fi
  "$FSR_INIT" enable
elif [ "$ADOPT" = "1" ]; then
  # Explicitly adopting a tunnel relinquishes any earlier claim. A panel-only
  # upgrade and automatic detection of D2K must preserve existing ownership.
  if [ "$EXPLICIT_ADOPT" = 1 ]; then rm -f "$FSR_ETC/usque.owned"; fi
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

  install_usque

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
    FSR_LIB=/opt/share/fsr/scripts/lib.sh
    _tr=auto
    if [ -r "\$FSR_LIB" ]; then
      . "\$FSR_LIB"
      fsr_load_conf
      _tr="\$USQUE_TRANSPORT"
    fi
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

fsr_load_conf
"$FSR_INIT" restart
if [ "$FSR_PLATFORM" = openwrt ]; then
  sleep 1
  [ -s "$FSR_PID" ] && kill -0 "$(cat "$FSR_PID")" 2>/dev/null || die "Не удалось запустить панель. Проверьте logread и порт $FSR_PORT."
fi

echo ""
echo "=============================================="
echo "  Веб-панель FSR запущена!"
echo "  Панель (ПК и телефон): http://$LAN_IP:$FSR_PORT"
echo "  CLI управление       : fsr status | selfcheck | backup | rollback"
echo "  Полное удаление      : sh $FSR_SHARE/uninstall.sh"
echo "=============================================="
