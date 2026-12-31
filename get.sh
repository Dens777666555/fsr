#!/bin/sh
# FSR (Free Smart Router) — one-command installer and updater
# Usage:
#   sh -c "$(curl -fsSL https://raw.githubusercontent.com/Dens777666555/fsr/main/get.sh)"
#   sh -c "$(wget -qO- https://raw.githubusercontent.com/Dens777666555/fsr/main/get.sh)"
set -eu

REPO="Dens777666555/fsr"
API_URL="https://api.github.com/repos/$REPO/releases/latest"
DL_BASE="https://github.com/$REPO/releases/download"

die() {
  printf '[FSR] Ошибка: %s\n' "$1" >&2
  exit 1
}

log() {
  printf '[FSR] %s\n' "$1"
}

usage() {
  cat <<'EOF'
Usage: get.sh [--dry-run] [--reinstall] [--skip-d2k] [--adopt] [--help]

  --dry-run     Показать план без установки пакетов и без изменений на роутере
  --reinstall   Запустить полную установку даже если FSR уже установлен
  --skip-d2k    Пропустить автоматическую установку D2K
  --adopt       Подключить внешний туннель usque0 без передачи управления
  --help, -h    Показать эту справку
EOF
}

DRY_RUN=0
REINSTALL=0
for arg in "$@"; do
  case "$arg" in
    --help|-h)
      usage
      exit 0
      ;;
    --dry-run)
      DRY_RUN=1
      ;;
    --reinstall)
      REINSTALL=1
      ;;
  esac
done

[ "$(id -u)" -eq 0 ] || die "Запустите установку от имени root."

PLATFORM="unknown"
PKG=""
if [ -r /etc/openwrt_release ]; then
  PLATFORM="openwrt"
  if command -v apk >/dev/null 2>&1; then
    PKG="apk"
  elif command -v opkg >/dev/null 2>&1; then
    PKG="opkg"
  fi
elif [ -x /opt/bin/opkg ]; then
  PLATFORM="keenetic_entware"
  PKG="entware"
  PATH="/opt/bin:/opt/sbin:$PATH"
  export PATH
fi

[ "$PLATFORM" != "unknown" ] || die "Не найден OpenWrt или Entware (/opt/bin/opkg)."

# Update existing installation in place unless --reinstall is passed.
if [ "$REINSTALL" -eq 0 ]; then
  if [ "$PLATFORM" = "keenetic_entware" ] && [ -x /opt/share/fsr/scripts/updater.sh ] && [ -f /opt/etc/fsr/fsr.conf ]; then
    if [ "$DRY_RUN" -eq 1 ]; then
      log "DRY-RUN: обнаружен установленный FSR ($PLATFORM) — при обычном запуске будет выполнено обновление через /opt/share/fsr/scripts/updater.sh fsr (без потери настроек)."
      exit 0
    fi
    log "FSR уже установлен — запускаю штатное обновление без потери настроек..."
    exec /opt/share/fsr/scripts/updater.sh fsr
  elif [ "$PLATFORM" = "openwrt" ] && [ -x /usr/share/fsr/scripts/updater.sh ] && [ -f /etc/fsr/fsr.conf ]; then
    if [ "$DRY_RUN" -eq 1 ]; then
      log "DRY-RUN: обнаружен установленный FSR ($PLATFORM) — при обычном запуске будет выполнено обновление через /usr/share/fsr/scripts/updater.sh fsr (без потери настроек)."
      exit 0
    fi
    log "FSR уже установлен — запускаю штатное обновление без потери настроек..."
    exec /usr/share/fsr/scripts/updater.sh fsr
  fi
fi

ensure_tools() {
  need_update=0
  if ! command -v curl >/dev/null 2>&1 && ! command -v wget >/dev/null 2>&1; then
    need_update=1
  fi
  if ! command -v tar >/dev/null 2>&1; then
    need_update=1
  fi
  if [ "$need_update" -eq 1 ]; then
    if [ "$DRY_RUN" -eq 1 ]; then
      log "DRY-RUN: для загрузки и распаковки потребуются базовые пакеты ($PKG: curl/wget, ca-certificates, tar). В режиме --dry-run пакеты не устанавливаются."
      if ! command -v curl >/dev/null 2>&1 && ! command -v wget >/dev/null 2>&1; then
        die "В режиме --dry-run отсутствует curl/wget; установите их или запустите без --dry-run."
      fi
      if ! command -v tar >/dev/null 2>&1; then
        die "В режиме --dry-run отсутствует tar; установите его или запустите без --dry-run."
      fi
      return 0
    fi
    log "Обновляю список пакетов и ставлю базовые утилиты ($PKG)..."
    case "$PKG" in
      apk)
        apk update >/dev/null 2>&1 || true
        apk add curl ca-bundle tar >/dev/null 2>&1 || true
        ;;
      opkg)
        opkg update >/dev/null 2>&1 || true
        opkg install curl ca-bundle tar >/dev/null 2>&1 || true
        ;;
      entware)
        opkg update >/dev/null 2>&1 || true
        opkg install curl ca-certificates tar >/dev/null 2>&1 || true
        ;;
    esac
  fi
}

fetch_url() {
  url="$1"
  out="$2"
  if command -v curl >/dev/null 2>&1; then
    # No hard --max-time: --speed-time cuts only a stall (<1 KiB/s for
    # 30 s); a slow link finishes. Progress (-#) only on a terminal.
    if [ -t 1 ]; then
      curl -q -fL -# --proto '=https' --proto-redir '=https' --connect-timeout 15 --speed-time 30 --speed-limit 1024 --retry 2 -o "$out" "$url"
    else
      curl -q -fsSL --proto '=https' --proto-redir '=https' --connect-timeout 15 --speed-time 30 --speed-limit 1024 --retry 2 -o "$out" "$url"
    fi
  elif command -v wget >/dev/null 2>&1; then
    wget -q -T 30 --tries=2 -O "$out" "$url"
  else
    die "Нужен curl или wget для загрузки релиза."
  fi
}

ensure_tools

WORK="$(mktemp -d /tmp/fsr-get.XXXXXX)" || die "Не удалось создать временный каталог в /tmp."
chmod 700 "$WORK"
cleanup() {
  rm -rf "$WORK"
}
trap cleanup 0 HUP INT TERM

VER="${FSR_VERSION:-}"
if [ -z "$VER" ]; then
  log "Проверяю последний релиз $REPO..."
  fetch_url "$API_URL" "$WORK/latest.json" || die "Не удалось получить список релизов с GitHub. Используйте ручную установку из README."
  VER="$(sed -n 's/.*"tag_name"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' "$WORK/latest.json" | head -n 1)"
fi

if ! printf '%s\n' "$VER" | awk '/^v[0-9]+\.[0-9]+\.[0-9]+$/ { ok=1 } END { exit !ok }'; then
  die "Некорректная версия релиза: ${VER:-пусто}."
fi

ARCHIVE="fsr-${VER}.tar.gz"
log "Скачиваю $ARCHIVE и SHA256SUMS..."
fetch_url "$DL_BASE/$VER/$ARCHIVE" "$WORK/$ARCHIVE" || die "Не удалось скачать $ARCHIVE."
fetch_url "$DL_BASE/$VER/SHA256SUMS" "$WORK/SHA256SUMS" || die "Не удалось скачать SHA256SUMS."

log "Проверяю контрольную сумму SHA-256..."
(
  cd "$WORK"
  awk -v f="$ARCHIVE" '$2 == f { print; found=1 } END { exit !found }' SHA256SUMS > "$WORK/check.sha256" || die "В SHA256SUMS нет записи для $ARCHIVE."
  sha256sum -c "$WORK/check.sha256"
) || die "Контрольная сумма $ARCHIVE не совпала! Установка остановлена."

mkdir -m 700 "$WORK/src"
tar -xzf "$WORK/$ARCHIVE" -C "$WORK/src" || die "Не удалось распаковать $ARCHIVE."

log "Запускаю установщик FSR $VER..."
cd "$WORK/src"
# Strip --reinstall while preserving all install.sh flags (--dry-run, --skip-d2k, --adopt, etc.).
n="$#"
i=0
while [ "$i" -lt "$n" ]; do
  arg="$1"
  shift
  if [ "$arg" != "--reinstall" ]; then
    set -- "$@" "$arg"
  fi
  i=$((i + 1))
done
sh ./install.sh "$@"