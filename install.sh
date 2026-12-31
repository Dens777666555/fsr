#!/bin/sh
# FSR (Free Smart Router) — Keenetic / Netcraze Entware and OpenWrt (opkg or apk)
# Supports:
#   sh install.sh            (smart inventory: skip up-to-date, update outdated, install missing)
#   sh install.sh --adopt    (use an existing tunnel, leave its binary and service alone)
#   sh install.sh --takeover-usque (Entware CLI, back up and replace S97usque)
#   sh install.sh --dry-run  (read-only inventory & action plan simulation — changes NOTHING)
#   sh install.sh --skip-d2k (do not install missing D2K)
set -e
PATH=/opt/sbin:/opt/bin:/usr/sbin:/usr/bin:/sbin:/bin
export PATH

SRC_DIR="$(cd "$(dirname "$0")" && pwd)"
ADOPT=0
TAKEOVER=0
DRY_RUN=0
ALLOW_UNVERIFIED=0
SKIP_D2K=0
for arg in "$@"; do
  case "$arg" in
    --adopt) ADOPT=1 ;;
    --takeover-usque) TAKEOVER=1 ;;
    --dry-run) DRY_RUN=1 ;;
    --skip-d2k) SKIP_D2K=1 ;;
    --allow-unverified) ALLOW_UNVERIFIED=1 ;;
    --help|-h)
      echo "Usage: $0 [--adopt | --takeover-usque] [--dry-run] [--skip-d2k] [--allow-unverified]"
      exit 0
      ;;
    *) echo "[FSR] Неизвестный аргумент: $arg" >&2; exit 1 ;;
  esac
done

FSR_LIB="$SRC_DIR/scripts/lib.sh"
. "$FSR_LIB"
. "$SRC_DIR/scripts/updater.sh"
die() { echo "[FSR] $*" >&2; exit 1; }
# A verified, panel-only update must preserve the existing tunnel owner and
# DNS settings. The updater holds its lock and already took the checkpoint.
EXPLICIT_ADOPT="$ADOPT"
PANEL_UPDATE=0
if [ "$TAKEOVER" = 1 ]; then
  [ "$FSR_PLATFORM" = keenetic_entware ] && [ "$ADOPT" = 0 ] &&
    [ "${FSR_SELF_UPDATE:-0}" != 1 ] && [ -z "${REQUEST_METHOD:-}${GATEWAY_INTERFACE:-}" ] ||
    die "--takeover-usque предназначен для ручного запуска на Entware без --adopt."
fi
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

[ "$FSR_PLATFORM" != unknown ] || die "Нужен OpenWrt с fw4 или Entware (/opt/bin/opkg)."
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
# BusyBox df -P keeps long device names on a single line. Available
# space is reported in KiB, on the filesystem that actually receives writes.
install_free_kb() {
  LC_ALL=C df -kP "$1" 2>/dev/null | awk '
    NR>1 && $4 ~ /^[0-9]+$/ { free=$4 }
    END { if (free=="") exit 1; print free }'
}

INSTALL_DISK="$FSR_DISK"
if [ "$FSR_PLATFORM" = openwrt ]; then
  PLATFORM_NAME=OpenWrt
  [ ! -d /overlay ] || INSTALL_DISK=/overlay
else
  PLATFORM_NAME="Keenetic / Entware"
fi
FREE_KB="$(install_free_kb "$INSTALL_DISK")" || die "Не удалось проверить свободное место на $INSTALL_DISK."
RAM_FREE="$(awk '/^MemFree:/ { print int($2/1024); exit }' /proc/meminfo 2>/dev/null)" || RAM_FREE=""
echo "[1/5] $PLATFORM_NAME ($FSR_PKG_MGR) | $MODEL | arch=$ARCH"
echo "      RAM=${RAM_MB} МБ, свободно: ${RAM_FREE:-?} МБ | $INSTALL_DISK: $((FREE_KB / 1024)) МБ свободно"
echo "      Профиль: $PROFILE (GOMEMLIMIT=${GOMEM}MiB)"
# A dry run can still show the full component plan on a small target.
check_install_space() {
  [ "$FREE_KB" -ge 20480 ] || die "Недостаточно места на $INSTALL_DISK: нужно не менее 20 МБ. Установка остановлена до записи файлов."
}
[ "$DRY_RUN" = 1 ] || check_install_space

D2K_ENABLED=0
D2K_STATE="не установлен"
D2K_ARCH=""
case "$ARCH" in
  arm64|mips) D2K_ARCH="$ARCH" ;;
  armv7) D2K_ARCH=arm ;;
  mipsle) D2K_ARCH=mipsel ;;
esac

d2k_path_occupied() {
  for _entry in /opt/d2k /opt/etc/init.d/S99d2k /etc/init.d/d2k /tmp/d2k/live.json; do
    if [ -e "$_entry" ] || [ -L "$_entry" ]; then return 0; fi
  done
  return 1
}

smartdns_exists() {
  command -v smartdns >/dev/null 2>&1 && return 0
  for _sd_path in /etc/config/smartdns /etc/init.d/smartdns /opt/etc/smartdns /opt/etc/init.d/S38smartdns; do
    if [ -e "$_sd_path" ] || [ -L "$_sd_path" ]; then return 0; fi
  done
  return 1
}

plan_stack() {
  D2K_INSTALL=0
  if fsr_d2k_present; then
    D2K_ENABLED=1
    D2K_CUR="$(head -c 80 /opt/d2k/release-id 2>/dev/null | tr -dc 'A-Za-z0-9._-')" || D2K_CUR=""
    D2K_STATE="${D2K_CUR:-обнаружен}"
    D2K_ACTION="подхватить без изменений"
  elif [ "$SKIP_D2K" = 1 ]; then
    D2K_ACTION="пропустить (--skip-d2k)"
  elif [ "$ADOPT" = 1 ] || [ "$TAKEOVER" = 1 ] || [ "$PANEL_UPDATE" = 1 ]; then
    D2K_ACTION="пропустить (сохранение служб)"
  elif d2k_path_occupied; then
    D2K_ACTION="предупреждение: путь D2K занят, пропускаю"
  elif [ -z "$D2K_ARCH" ]; then
    D2K_ACTION="предупреждение: нет сборки для $ARCH, пропускаю"
  else
    D2K_ACTION="установить d2k-$D2K_ARCH.tar.gz (SHA-256 из latest.json)"
    D2K_INSTALL=1
  fi

  SMART_INSTALL=0
  if [ "$DNS_OWNER" = foreign ]; then
    DNS_ACTION="порт $DNS_PORT занят другой службой, режим external"
  elif [ "$NEW_CONF" != 1 ] || [ "$ADOPT" = 1 ] || [ "$TAKEOVER" = 1 ]; then
    DNS_ACTION="сохранить настройки"
  elif smartdns_exists; then
    DNS_ACTION="SmartDNS уже есть, не изменять"
  elif [ "$DNS_OWNER" != free ]; then
    DNS_ACTION="не удаётся проверить порт $DNS_PORT, пропустить"
  else
    SMART_INSTALL=1
    DNS_ACTION="установить через $FSR_PKG_MGR, изолированный порт $DNS_PORT"
  fi
  [ -z "$EXT_DNS" ] || DNS_ACTION="$DNS_ACTION (сохранить внешний DNS $EXT_DNS)"
  if [ "$ADOPT" = 1 ]; then
    USQ_ACTION="сохранить службу и профиль (--adopt)"
  elif [ -z "${USQ_ACTION:-}" ]; then
    if fsr_usque_softfloat "$ARCH"; then USQ_ACTION="проверить usque $ARCH softfloat из релиза FSR (SHA-256)"
    elif fsr_usque_owned; then USQ_ACTION="сохранить профиль FSR"
    else USQ_ACTION="установить usque $ARCH (SHA-256), зарегистрировать WARP"; fi
  fi
}

# The manifest selects an immutable release, never an arbitrary URL or
# command. Use the upstream offline installer only after checking every file.
install_d2k() (
  umask 077
  UPD_WORK="$(mktemp -d "$FSR_RUN/d2k.XXXXXX")" || exit 1
  trap 'rm -rf "$UPD_WORK"' 0
  trap 'exit 1' HUP INT TERM
  asset="d2k-$D2K_ARCH.tar.gz"
  UPD_URL=https://github.com/necronicle/d2k/releases/latest/download
  fsr_update_download latest.json 131072 15 || exit 1
  tag="$(jq -ser 'select(length==1) | .[0].release_id | strings' "$UPD_WORK/latest.json")" || exit 1
  case "$tag" in ''|*[!a-zA-Z0-9_-]*|-*) exit 1 ;; esac
  [ "${#tag}" -le 96 ] || exit 1
  digest="$(jq -er --arg arch "$D2K_ARCH" '.assets[$arch].sha256 | strings' "$UPD_WORK/latest.json")" || exit 1
  case "$digest" in *[!a-fA-F0-9]*) exit 1 ;; esac
  [ "${#digest}" = 64 ] || exit 1
  printf '%s  %s\n' "$digest" "$asset" > "$UPD_WORK/digest" || exit 1
  UPD_URL="https://github.com/necronicle/d2k/releases/download/$tag"
  [ "$(install_free_kb "$FSR_RUN")" -ge 20480 ] || exit 1
  fsr_update_download "$asset" 12582912 90 || exit 1
  fsr_update_verify "$asset" digest || { echo "[FSR] D2K: ошибка SHA-256." >&2; exit 1; }
  fsr_update_tar_safe "$UPD_WORK/$asset" d2k || exit 1
  # Reserve space for the package manager, WARP and FSR as well as
  # upstream's own temporary workspace. /tmp may be RAM-backed.
  size="$(awk '{n+=$3} END {print int(n/1024)+1}' "$UPD_WORK/members")" || exit 1
  [ "$(install_free_kb "$INSTALL_DISK")" -ge "$((size + 20480))" ] &&
    [ "$(install_free_kb "$FSR_RUN")" -ge "$((size + 16384))" ] ||
    { echo "[FSR] Мало места для распаковки D2K." >&2; exit 1; }
  tree="$UPD_WORK/release"
  mkdir "$tree" && tar -xzf "$UPD_WORK/$asset" -C "$tree" &&
    [ -s "$tree/scripts/install.sh" ] && sh -n "$tree/scripts/install.sh" || exit 1
  rm -f "$UPD_WORK/$asset"
  ! fsr_d2k_present && ! d2k_path_occupied || exit 1
  env -i PATH="$PATH" D2K_SOURCE=local D2K_LOCAL="$tree" D2K_RELEASE_ID="$tag" \
    sh "$tree/scripts/install.sh" </dev/null && fsr_d2k_present
)

install_smartdns() {
  [ "$SMART_INSTALL" = 1 ] || return 0
  # Recheck after D2K and dependency installation. Never take over a
  # package, an existing service, a system resolver or another listener.
  if smartdns_exists || fsr_pkg_installed smartdns; then return 0
  else [ "$?" = 1 ] || return 1; fi
  [ "$(fsr_smartdns_state)" = free ] || return 1
  if [ -z "$MISSING_PKGS" ]; then fsr_pkg_update >/dev/null 2>&1 || return 1; fi
  fsr_pkg_install smartdns && command -v smartdns >/dev/null 2>&1 || return 1
  if [ -z "$EXT_DNS" ] && [ "$(fsr_smartdns_state)" = free ]; then SMART_LOCAL=1; fi
}

install_deps() {
  [ -n "$MISSING_PKGS" ] || return 0
  echo "[FSR] Устанавливаю зависимости:$MISSING_PKGS"
  fsr_pkg_update >/dev/null 2>&1 || die "Не удалось обновить список пакетов $FSR_PKG_MGR."
  for pkg in $MISSING_PKGS; do
    fsr_pkg_install "$pkg" || die "Не удалось установить $pkg через $FSR_PKG_MGR."
  done
}

# Inspect /etc/fsr during an incomplete install (before fsr.conf exists).
# Mode "initial": before .installed exists — only empty /etc/fsr or /etc/fsr/backup
#   (empty or containing a valid initial snapshot).
# Mode "owned": .installed ("FSR OpenWrt") already exists, or on Keenetic a
#   valid initial snapshot exists, e.g. interrupted after creating presets/ or
#   usque/ before fsr.conf was written — only known FSR entries, never
#   symlinks or foreign files.
# Prints a short human-readable reason on failure and exits 1 without deleting anything.
fsr_incomplete_check() (
  set +f
  _mode="${1:-initial}"
  if [ -L "$FSR_ETC" ]; then echo "символическая ссылка: $FSR_ETC"; exit 1; fi
  if [ ! -d "$FSR_ETC" ] || [ ! -r "$FSR_ETC" ] || [ ! -x "$FSR_ETC" ]; then
    echo "недоступный или не являющийся каталогом путь: $FSR_ETC"; exit 1
  fi
  if [ -L "$FSR_CONF" ] || [ -e "$FSR_CONF" ]; then
    echo "уже существует файл настроек: $FSR_CONF"; exit 1
  fi
  if [ -L "$FSR_BACKUP" ]; then echo "символическая ссылка: $FSR_BACKUP"; exit 1; fi
  for _item in "$FSR_ETC"/* "$FSR_ETC"/.[!.]* "$FSR_ETC"/..?*; do
    [ -e "$_item" ] || [ -L "$_item" ] || continue
    if [ -L "$_item" ]; then echo "символическая ссылка: $_item"; exit 1; fi
    case "$_item" in
      "$FSR_BACKUP") ;;
      "$FSR_PRESETS"|"$FSR_USQUE_DIR")
        if [ "$_mode" = owned ] && [ -d "$_item" ]; then :
        else echo "неожиданный элемент: $_item"; exit 1; fi ;;
      "$FSR_ETC/usque.owned"|"$FSR_ETC/adopt"|"$FSR_ETC/smartdns.conf")
        if [ "$_mode" = owned ] && [ -f "$_item" ]; then :
        else echo "неожиданный элемент: $_item"; exit 1; fi ;;
      *)
        echo "посторонний элемент: $_item"; exit 1 ;;
    esac
  done
  if [ -e "$FSR_BACKUP/initial" ] || [ -L "$FSR_BACKUP/initial" ]; then
    if ! fsr_snapshot_valid "$FSR_BACKUP/initial"; then
      echo "неполная или повреждённая копия: $FSR_BACKUP/initial"; exit 1
    fi
    for _item in "$FSR_BACKUP"/* "$FSR_BACKUP"/.[!.]* "$FSR_BACKUP"/..?*; do
      [ -e "$_item" ] || [ -L "$_item" ] || continue
      if [ -L "$_item" ]; then echo "символическая ссылка: $_item"; exit 1; fi
      case "$_item" in
        "$FSR_BACKUP/initial") ;;
        "$FSR_BACKUP/latest.path") [ -f "$_item" ] || { echo "неожиданный элемент: $_item"; exit 1; } ;;
        *) echo "посторонний элемент в резервных копиях: $_item"; exit 1 ;;
      esac
    done
    exit 0
  fi
  [ ! -e "$FSR_BACKUP" ] && exit 0
  if [ ! -d "$FSR_BACKUP" ] || [ ! -r "$FSR_BACKUP" ] || [ ! -x "$FSR_BACKUP" ]; then
    echo "недоступный каталог резервных копий: $FSR_BACKUP"; exit 1
  fi
  for _item in "$FSR_BACKUP"/* "$FSR_BACKUP"/.[!.]* "$FSR_BACKUP"/..?*; do
    [ -e "$_item" ] || [ -L "$_item" ] || continue
    echo "посторонний элемент в резервных копиях: $_item"; exit 1
  done
)

# Identical read-only preflight for a fresh or interrupted OpenWrt install.
# Repeat under the operation lock before using the original checkpoint.
check_incomplete_etc() {
  [ -e "$FSR_ETC" ] || [ -L "$FSR_ETC" ] || return 0
  _etc_mode=initial
  if grep -qx 'FSR OpenWrt' "$FSR_SHARE/.installed" 2>/dev/null; then _etc_mode=owned; fi
  if ! _etc_reason="$(fsr_incomplete_check "$_etc_mode")"; then
    die "Путь уже занят: $FSR_ETC ($_etc_reason). Ничего не удалено; проверьте каталог вручную."
  fi
}

inventory_openwrt() {
  [ -r /etc/rc.common ] && [ -r /lib/functions/procd.sh ] || die "Не найден procd."
  command -v nft >/dev/null 2>&1 || die "Не найден nft (требуется fw4)."
  command -v "$FSR_PKG_MGR" >/dev/null 2>&1 || die "Не найден $FSR_PKG_MGR."
  fsr_valid_ipv4_or_cidr "$LAN_IP" && [ "$LAN_IP" != 0.0.0.0 ] || die "Нет LAN IPv4 на $LAN_IFACE."
  for _dest in "$FSR_INIT" "$FSR_BIN/fsr" "$FSR_SHARE" "$FSR_ETC"; do
    [ ! -L "$_dest" ] || die "Символическая ссылка на месте установки: $_dest"
    if [ "$_dest" = "$FSR_ETC" ] && [ "$NEW_CONF" = 1 ]; then
      check_incomplete_etc
      continue
    fi
    if [ -e "$_dest" ] && ! grep -qx 'FSR OpenWrt' "$FSR_SHARE/.installed" 2>/dev/null; then
      die "Путь уже занят: $_dest (отсутствует маркер установки $FSR_SHARE/.installed). Ничего не удалено."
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
    fsr_usque_softfloat "$ARCH" || command -v unzip >/dev/null 2>&1 || MISSING_PKGS="$MISSING_PKGS unzip"
  fi
  echo "      LAN=$LAN_IFACE $LAN_IP ($LAN_SUB) | procd + uhttpd + nftables"
  echo "      --adopt=$ADOPT | Пакеты ($FSR_PKG_MGR):${MISSING_PKGS:- нет недостающих}"
  # Package installation follows the read-only checks and backup.
}

inventory_entware() {
  [ -n "$LAN_IP" ] || LAN_IP="192.168.1.1"
  echo "      LAN=$LAN_IP ($LAN_SUB)"
  for pkg in lighttpd lighttpd-mod-cgi jq curl ca-bundle; do
    if fsr_pkg_installed "$pkg"; then
      continue
    else
      [ "$?" = 1 ] || die "Не удалось проверить установленные пакеты $FSR_PKG_MGR."
      MISSING_PKGS="$MISSING_PKGS $pkg"
    fi
  done

  USQ_ACTION="скачать $ARCH (с проверкой SHA-256) + WARP + S97usque"
  if fsr_usque_softfloat "$ARCH"; then
    USQ_ACTION="установить usque $ARCH softfloat из релиза FSR (SHA-256) + WARP + S97usque"
  elif [ "$DRY_RUN" = 0 ] && [ "$TAKEOVER" = 0 ] && [ "$ADOPT" = 0 ] && command -v curl >/dev/null 2>&1 && command -v jq >/dev/null 2>&1; then
    USQ_LATEST="$(curl -q -s --proto '=https' --proto-redir '=https' -m 4 -H 'User-Agent: FSR-Installer' https://api.github.com/repos/Diniboy1123/usque/releases/latest 2>/dev/null | jq -r '.tag_name // ""' 2>/dev/null || true)"
  fi
  if [ "$TAKEOVER" = 1 ]; then
    USQ_ACTION="--takeover-usque: бэкап S97usque и fsr.conf в $FSR_BACKUP, передача S97usque под управление FSR. Бинарник и профиль сохраняются."
  elif [ "$ADOPT" = 1 ]; then
    USQ_ACTION="сохранить бинарник, профиль и службу"
  elif [ -x /opt/sbin/usque ] && fsr_usque_owned; then
    if [ "$DRY_RUN" = 0 ] && ! fsr_usque_softfloat "$ARCH"; then
      USQ_CUR="$(fsr_update_usque_version "$FSR_USQUE_BIN")" || die "Не удалось запустить usque (код $?)."
    fi
    if [ -n "$USQ_LATEST" ] && [ -n "$USQ_CUR" ] && [ "$USQ_CUR" != "$USQ_LATEST" ]; then
      USQ_ACTION="обновить бинарник $USQ_CUR -> $USQ_LATEST (SHA-256, config.json сохранится)"
    elif [ -x /opt/etc/init.d/S97usque ]; then
      USQ_ACTION="сохранить профиль и проверить обновление usque ${USQ_CUR:-при установке}"
    else
      USQ_ACTION="создать S97usque и маршруты FSR"
    fi
  fi

  if [ "$TAKEOVER" = 0 ] && [ "$ADOPT" = 0 ] && ! fsr_usque_softfloat "$ARCH" &&
     { [ ! -x "$FSR_USQUE_BIN" ] || { [ -n "$USQ_LATEST" ] && [ -n "${USQ_CUR:-}" ] && [ "$USQ_CUR" != "$USQ_LATEST" ]; }; }; then
    command -v unzip >/dev/null 2>&1 || MISSING_PKGS="$MISSING_PKGS unzip"
  fi
  echo "  • Зависимости : $([ -n "$MISSING_PKGS" ] && echo "доустановить:$MISSING_PKGS" || echo "все установлены (пропуск)")"
  echo "  • Режим       : $([ "$ADOPT" = "1" ] && echo "бережный --adopt" || echo "полная установка")"
  if ! fsr_probe_udp_tool >/dev/null; then
    echo "  • Для проверки WARP по UDP можно установить netcat (opkg install netcat) или socat (opkg install socat)."
  fi
  echo ""
}

# A takeover is an explicit SSH/CLI operation. Never run a foreign init
# script, even for "status". Check all files and identify any live process
# again under the update lock before touching the service.
S97=/opt/etc/init.d/S97usque
USQ_PID=/opt/var/run/usque.pid
takeover_check() (
  fsr_load_conf
  fsr_valid_ifname "$USQUE_IFACE" && [ "$USQUE_IFACE" != opera0 ] || exit 1
  [ ! -e "$FSR_RUN/arm.state" ] && [ ! -L "$FSR_USQUE_DIR" ] && [ ! -L "$FSR_ETC" ] || exit 1
  for file in "$S97" "$FSR_USQUE_BIN" "$FSR_USQUE_DIR/config.json" "$FSR_CONF" "$USQ_PID" \
      "$FSR_ETC/adopt" "$FSR_ETC/usque.owned" "$FSR_USQUE_DIR/on-connect.sh" "$FSR_USQUE_DIR/on-disconnect.sh"; do
    [ ! -L "$file" ] && { [ ! -e "$file" ] || [ -f "$file" ]; } || exit 1
  done
  [ -s "$S97" ] && [ -x "$FSR_USQUE_BIN" ] && [ -s "$FSR_USQUE_DIR/config.json" ] || exit 1
  pid=""
  if [ -f "$USQ_PID" ]; then
    pid="$(cat "$USQ_PID")" || exit 1
    case "$pid" in ''|1|0*|*[!0-9]*) exit 1 ;; esac
    [ "${#pid}" -le 7 ] || exit 1
    if [ ! -d "/proc/$pid" ]; then
      if kill -0 "$pid" 2>/dev/null; then exit 1; fi
      pid=""
    fi
  fi
  set +f
  for dir in /proc/[1-9]*; do
    [ -r "$dir/comm" ] || continue
    read -r name < "$dir/comm" || continue
    if [ "$name" = usque ] && [ "$dir" != "/proc/$pid" ]; then exit 1; fi
  done
  if [ -z "$pid" ]; then
    if fsr_warp_link_up "$USQUE_IFACE"; then exit 1; fi
    echo stopped
    exit 0
  fi
  exe="$(readlink -f "$FSR_USQUE_BIN")" || exit 1
  [ -n "$exe" ] && [ "$(readlink "/proc/$pid/exe")" = "$exe" ] && kill -0 "$pid" 2>/dev/null || exit 1
  start="$(awk '{sub(/^.*\) /,""); if ($1!="Z") print $20}' "/proc/$pid/stat")" || exit 1
  case "$start" in ''|*[!0-9]*) exit 1 ;; esac
  # Accept relative config.json only from the actual usque directory.
  relative=0
  cwd="$(readlink "/proc/$pid/cwd" 2>/dev/null || true)"
  if [ -n "$cwd" ] && [ "$cwd" = "$(readlink -f "$FSR_USQUE_DIR")" ]; then relative=1; fi
  tr '\000' '\n' < "/proc/$pid/cmdline" | awk -v exe="$FSR_USQUE_BIN" -v dev="$USQUE_IFACE" \
      -v cfg="$FSR_USQUE_DIR/config.json" -v run="$FSR_RUN/usque-profile.json" -v relative="$relative" '
    function config(path) {
      configs++
      profile=(path==cfg || path==run || (relative && (path=="config.json" || path=="./config.json")))
    }
    NR==1 {bin=($0==exe); next}
    $0=="nativetun" {tun++; next}
    $0=="-c" || $0=="--config" {if ((getline path)!=1) bad=1; else config(path); next}
    /^(-c|--config)=/ {config(substr($0,index($0,"=")+1)); next}
    $0=="-n" || $0=="--interface-name" {if ((getline name)!=1) bad=1; else {names++; iface=(name==dev)}; next}
    /^(-n|--interface-name)=/ {names++; iface=(substr($0,index($0,"=")+1)==dev); next}
    END {
      if (!configs && relative) config("config.json")
      exit !(!bad && bin && tun==1 && configs==1 && profile && names==1 && iface)
    }' || exit 1
  echo "$pid $start"
)

takeover_restore() {
  # Never leave a running new process without its management files.
  fsr_stop_pid "$USQ_PID" usque || return 1
  fsr_snapshot_valid "$TAKEOVER_BACKUP" || return 1
  for file in "$FSR_USQUE_DIR/on-connect.sh" "$FSR_USQUE_DIR/on-disconnect.sh" \
      "$FSR_ETC/usque.owned" "$FSR_ETC/adopt" "$S97"; do
    saved="$TAKEOVER_BACKUP/takeover/${file##*/}"
    if [ "$file" = "$S97" ]; then saved="$TAKEOVER_BACKUP/S97usque"; fi
    if [ -f "$saved" ]; then
      fsr_restore_file "$saved" "$file" || return 1
    else
      rm -f "$file" || return 1
    fi
  done
  echo "[FSR] Прежние файлы S97usque восстановлены. Проверьте запуск службы по SSH." >&2
}

takeover_start() {
  [ "$(takeover_check)" = "$TAKEOVER_STATE" ] || die "Состояние usque изменилось. Операция остановлена."
  if [ "$TAKEOVER_STATE" != stopped ]; then
    pid="${TAKEOVER_STATE%% *}"
    kill -TERM "$pid" || die "Не удалось остановить прежний usque."
    for wait_step in 1 2 3 4 5; do
      [ -d "/proc/$pid" ] || break
      sleep 1
    done
    [ ! -d "/proc/$pid" ] || die "Прежний usque ещё работает."
  fi
  [ "$(takeover_check)" = stopped ] || die "Проверьте прежний процесс usque и интерфейс туннеля."
  trap 'takeover_restore || echo "[FSR] Ошибка восстановления. Копия: $TAKEOVER_BACKUP" >&2; fsr_update_unlock' 0
  rm -f "$FSR_ETC/adopt"
  fsr_restore_file "$SRC_DIR/etc/init.d/S97usque" "$S97" 755
  marker="$(mktemp "$FSR_ETC/.owned.XXXXXX")"
  printf '%s\n' 'Managed by FSR' > "$marker"
  mv -f "$marker" "$FSR_ETC/usque.owned"
  fsr_usque_managed || die "Не удалось проверить владельца S97usque."
  install_tunnel_hooks
  "$S97" start && fsr_pid_running "$USQ_PID" usque || die "Не удалось запустить S97usque."
}

# Inventory is read-only, including on a real install. In particular, no
# package index, lock, directory or file is created before these checks.
NEW_CONF=0
[ -f "$FSR_CONF" ] || NEW_CONF=1
if [ "$NEW_CONF" = 1 ]; then
  CHOSEN_RT="$(fsr_choose_route_table)" || die "Нет свободной таблицы 190–199 или недоступен ip rule."
  echo "[FSR] Таблица маршрутизации: $CHOSEN_RT"
fi
if [ "$PANEL_UPDATE" = 0 ]; then
  (
    fsr_load_conf
    fsr_panel_port_available "$FSR_PORT" || die "Порт панели $FSR_PORT занят или недоступен для проверки."
    if [ "$NEW_CONF" = 0 ]; then
      case "$ROUTE_TABLE" in 19[0-9]) ;; *) die "Недопустимая таблица FSR." ;; esac
      rules="$(ip rule show 2>/dev/null)" &&
        fsr_table_free "$ROUTE_TABLE" "$rules" "$FSR_RUN/routes.applied" ||
        die "Таблица $ROUTE_TABLE уже занята или недоступна для проверки."
    fi
  ) || exit 1
  if [ "$TAKEOVER" = 1 ]; then
    TAKEOVER_STATE="$(takeover_check)" || die "Проверьте S97usque, профиль, активный PID и блокировку отката. При неоднозначном PID остановите внешний usque вручную."
  elif ! fsr_usque_owned; then
    for _existing in "$FSR_USQUE_BIN" "$FSR_USQUE_DIR/config.json" "$FSR_USQUE_DIR/awg.json" "$FSR_USQUE_DIR/routes.sh" \
        "$FSR_USQUE_DIR/on-connect.sh" "$FSR_USQUE_DIR/on-disconnect.sh"; do
      if [ -e "$_existing" ] || [ -L "$_existing" ]; then ADOPT=1; fi
    done
    if [ "$FSR_PLATFORM" = keenetic_entware ] &&
       { [ -e /opt/etc/init.d/S97usque ] || [ -L /opt/etc/init.d/S97usque ]; }; then ADOPT=1; fi
    if ip link show usque0 2>/dev/null | grep -q 'UP'; then ADOPT=1; fi
  fi
fi

DNS_PORT="$(fsr_load_conf; fsr_smartdns_port)"
DNS_OWNER="$(SMARTDNS_PORT="$DNS_PORT" fsr_smartdns_state)"
if [ "$FSR_PLATFORM" = openwrt ]; then
  inventory_openwrt
elif [ "$PANEL_UPDATE" != 1 ]; then
  inventory_entware
fi

plan_stack
echo "      План установки:"
echo "  • D2K — $D2K_STATE, $D2K_ACTION"
echo "  • SmartDNS — $DNS_ACTION"
echo "  • WARP — $USQ_ACTION"
echo "  • Панель FSR $FSR_VERSION — $FSR_HTTPD, $FSR_SHARE"
if [ "$DRY_RUN" = "1" ]; then
  check_install_space
  echo "[DRY-RUN] Проверка завершена успешно. Ни один файл и ни одна служба не изменены."
  exit 0
fi

if [ "$PANEL_UPDATE" = 1 ]; then
  # Older updaters already own the directory but do not pass a receipt.
  # Borrow it only for this installer, leaving its release to the updater.
  if [ "$DRY_RUN" = 0 ] && ! fsr_in_operation; then
    held="$FSR_RUN/update.lock"
    [ -d "$held" ] || held="$FSR_RUN/updater.lock"
    [ ! -L "$held" ] && fsr_lock_receipt "$held" || die "Не удалось подтвердить блокировку обновления."
    trap 'rm -f "$FSR_LOCK_RECEIPT"' 0
    trap 'exit 1' HUP INT TERM
  fi
fi

# The very first snapshot contains the chosen defaults, not an empty folder.
# A later install always snapshots the existing on-disk configuration.
seed_initial() (
  _seed="$(mktemp -d "$FSR_RUN/seed.XXXXXX")" || exit 1
  trap 'rm -rf "$_seed"' 0
  FSR_CONF="$_seed/fsr.conf"
  cp "$SRC_DIR/etc/fsr.conf.example" "$FSR_CONF" || exit 1
  fsr_set_conf PROFILE "$PROFILE" && fsr_set_conf GOMEMLIMIT_MB "$GOMEM" &&
    fsr_set_conf LAN_IFACE "$LAN_IFACE" && fsr_set_conf LAN_SUBNET "$LAN_SUB" &&
    fsr_set_conf SMARTDNS_PORT 5354 && fsr_set_conf ROUTE_TABLE "$CHOSEN_RT" || exit 1
  if [ "$DNS_OWNER" = foreign ]; then
    fsr_set_conf SMARTDNS_MODE external && fsr_set_conf MOD_SMARTDNS 0 || exit 1
  fi
  fsr_set_conf MOD_D2K "$D2K_ENABLED" || exit 1
  if [ "$FSR_PLATFORM" = openwrt ]; then
    fsr_set_conf USQUE_TRANSPORT auto || exit 1
  elif [ "$PROFILE" = lite ] || [ "$PROFILE" = standard ]; then
    fsr_set_conf TG_BACKEND usque || exit 1
  fi
  [ -d "$FSR_PRESETS" ] || FSR_PRESETS="$SRC_DIR/etc/presets"
  fsr_backup_create initial "Исходная конфигурация FSR" "${1:-}"
)

if [ "$PANEL_UPDATE" = 0 ]; then
  fsr_begin_operation || die "Другая операция FSR ещё выполняется."
  if [ "$TAKEOVER" = 1 ]; then
    [ "$(takeover_check)" = "$TAKEOVER_STATE" ] || die "Состояние usque изменилось."
    if [ "$NEW_CONF" = 1 ]; then
      TAKEOVER_BACKUP="$(seed_initial takeover)" || die "Не удалось создать исходную копию S97usque и fsr.conf."
    else
      TAKEOVER_BACKUP="$(fsr_backup_create "takeover-$(date '+%Y%m%d-%H%M%S')-$$" "Перед передачей S97usque" takeover)" ||
        die "Не удалось сохранить S97usque и fsr.conf."
    fi
    [ -s "$TAKEOVER_BACKUP/S97usque" ] && fsr_snapshot_valid "$TAKEOVER_BACKUP" || die "Не удалось проверить бэкап S97usque."
    echo "[FSR] Резервная копия S97usque и fsr.conf сохранена в $TAKEOVER_BACKUP"
  elif [ "$NEW_CONF" = 1 ]; then
    if [ "$FSR_PLATFORM" = openwrt ]; then check_incomplete_etc; fi
    if [ -d "$FSR_BACKUP/initial" ] && [ "$FSR_PLATFORM" = keenetic_entware ]; then
      # Keenetic has no .installed marker: an interrupted install may have
      # already created backup/, presets/, usque/ and FSR marker files.
      # Preserve a valid initial snapshot only when $FSR_ETC contains
      # nothing but those own entries (fsr_incomplete_check owned).
      if ! _etc_reason="$(fsr_incomplete_check owned)"; then
        die "Путь уже занят: $FSR_ETC ($_etc_reason). Ничего не удалено; проверьте каталог вручную."
      fi
      echo "[FSR] Найдена исправная исходная копия (initial) от незавершённой установки — сохраняю и продолжаю."
    elif [ -d "$FSR_BACKUP/initial" ] &&
       { [ "$FSR_PLATFORM" = openwrt ] || fsr_incomplete_check initial >/dev/null; }; then
      echo "[FSR] Найдена исправная исходная копия (initial) от незавершённой установки — сохраняю и продолжаю."
    else
      seed_initial >/dev/null || die "Не удалось создать начальную резервную копию FSR."
    fi
  elif [ ! -d "$FSR_BACKUP/initial" ]; then
    fsr_backup_create initial "Перед установкой FSR" >/dev/null || die "Не удалось сохранить исходную конфигурацию FSR."
  else
    fsr_auto_checkpoint "Перед обновлением FSR" >/dev/null || die "Не удалось создать точку отката FSR."
  fi
  install_deps
fi

[ ! -L "$FSR_WWW" ] && [ ! -L "$FSR_WWW/cgi-bin" ] || die "Небезопасный путь веб-панели."
for _web in index.html assets.js i18n.js manifest.json favicon.svg cgi-bin/api.cgi; do
  [ ! -L "$FSR_WWW/$_web" ] && { [ ! -e "$FSR_WWW/$_web" ] || [ -f "$FSR_WWW/$_web" ]; } || die "Небезопасный путь: $FSR_WWW/$_web"
done
mkdir -p "$FSR_PRESETS" "$FSR_BACKUP" "$FSR_SCRIPTS" "$FSR_WWW/cgi-bin" "$FSR_BIN"
if [ "$FSR_PLATFORM" = openwrt ]; then
  chmod 700 "$FSR_ETC"
  printf 'FSR OpenWrt\n' > "$FSR_SHARE/.installed"
else
  mkdir -p /opt/var/run
fi


echo "[2/5] D2K — $D2K_ACTION"
if [ "$D2K_INSTALL" = 1 ]; then
  if install_d2k; then
    D2K_ENABLED=1
    echo "      D2K установлен, SHA-256 подтверждён."
  else
    echo "[FSR] Внимание: D2K не установлен. Проверьте сеть, свободное место и выпуск. Продолжаю установку." >&2
  fi
fi

echo "[3/5] SmartDNS — $DNS_ACTION"
SMART_LOCAL=0
if ! install_smartdns; then
  echo "[FSR] Внимание: SmartDNS недоступен, сохраняю текущий DNS." >&2
fi

# Preserve the old executable until the replacement has passed its checksum,
# MIPS ABI and native version checks. --allow-unverified never applies here.
install_usque_softfloat() (
  umask 077
  fsr_ensure_run_dir || exit 1
  UPD_WORK="$(mktemp -d "$FSR_RUN/usque-dl.XXXXXX")" || exit 1
  UPD_SWAP=""
  trap 'rm -rf "$UPD_WORK"; [ -z "$UPD_SWAP" ] || rm -rf "$UPD_SWAP"' 0
  trap 'exit 1' HUP INT TERM
  echo "      Загружаю usque-linux-$ARCH-softfloat из релиза FSR..."
  fsr_update_release usque || die "Не удалось проверить релиз FSR."
  fsr_update_usque_stage || die "Не прошла проверка usque $ARCH softfloat (релиз FSR, SHA256SUMS-usque-softfloat, ABI или версия, код $?)."
  [ "$(install_free_kb "$INSTALL_DISK")" -ge 2048 ] || die "Недостаточно места для панели FSR."
  mv -f "$UPD_SWAP/usque" "$FSR_USQUE_BIN" || die "Не удалось установить usque."
  echo "      usque $UPD_TAG softfloat, SHA-256 и запуск проверены."
)

mark_usque_owned() {
  _owner="$(mktemp "$FSR_ETC/usque.owned.XXXXXX")" || return 1
  printf 'Managed by FSR\n' > "$_owner" && mv -f "$_owner" "$FSR_ETC/usque.owned"
}

install_usque() {
  if ! fsr_usque_owned; then
    [ ! -e "$FSR_USQUE_BIN" ] && [ ! -L "$FSR_USQUE_BIN" ] &&
      [ ! -L "$FSR_USQUE_DIR" ] && [ ! -e "$FSR_USQUE_DIR/config.json" ] ||
      die "Внешний usque оставлен без изменений."
  fi
  NEED_USQ=0
  if [ ! -x "$FSR_USQUE_BIN" ]; then
    NEED_USQ=1
  elif fsr_usque_softfloat "$ARCH"; then
    fsr_update_usque_current || die "Не удалось проверить установленный usque."
    if fsr_update_component_needed usque "$FSR_USQUE_SOFTFLOAT_VERSION"; then
      echo "      Установленный usque ($_current) требует сборку softfloat."
      NEED_USQ=1
    elif [ "$_repair" = 1 ]; then
      die "Для usque $_current нет совместимой сборки softfloat без понижения версии."
    fi
  else
    if [ -z "${USQ_CUR:-}" ]; then
      USQ_CUR="$(fsr_update_usque_version "$FSR_USQUE_BIN")" || die "Не удалось запустить usque (код $?)."
    fi
    if [ -n "$USQ_LATEST" ] && [ "$USQ_CUR" != "$USQ_LATEST" ]; then NEED_USQ=1; fi
  fi
  if [ "$NEED_USQ" = 1 ] && fsr_usque_softfloat "$ARCH"; then
    install_usque_softfloat || die "Установка MIPS usque прервана."
    mark_usque_owned || die "Не удалось сохранить владельца usque."
  elif [ "$NEED_USQ" = 1 ]; then
    USQ_API_URL="https://api.github.com/repos/Diniboy1123/usque/releases/latest"
    [ -n "${USQUE_VERSION:-}" ] && USQ_API_URL="https://api.github.com/repos/Diniboy1123/usque/releases/tags/${USQUE_VERSION}"
    echo "      Загружаю Diniboy1123/usque ($ARCH) с обязательной проверкой SHA-256..."
    REL_JSON="$(fsr_curl -H 'User-Agent: FSR-Installer' "$USQ_API_URL" 2>/dev/null || true)"
    USQUE_NAME="$(printf '%s' "$REL_JSON" | jq -r --arg a "$ARCH" '.assets[] | select(.name | endswith("_linux_" + $a + ".zip")) | .name' | head -n 1 || true)"
    USQUE_URL="$(printf '%s' "$REL_JSON" | jq -r --arg n "$USQUE_NAME" '.assets[] | select(.name == $n) | .browser_download_url' | head -n 1 || true)"
    SUMS_URL="$(printf '%s' "$REL_JSON" | jq -r '.assets[] | select(.name == "checksums.txt") | .browser_download_url' | head -n 1 || true)"

    case "$USQUE_NAME" in *[!A-Za-z0-9._-]*) die "Недопустимое имя файла usque." ;; esac
    # An unrecognised CPU may still have a release upstream. Try the
    # official catalogue, but do not prevent the panel from being installed
    # when neither project publishes a build for this CPU.
    if [ -z "$D2K_ARCH" ] && [ -z "$USQUE_NAME" ] && [ ! -e "$FSR_USQUE_BIN" ] &&
       printf '%s' "$REL_JSON" | jq -e '.assets | type == "array" and length > 0' >/dev/null 2>&1; then
      echo "[FSR] Внимание: нет сборки usque для $ARCH. Продолжаю установку панели без WARP." >&2
      return 0
    fi
    if [ -n "$USQUE_URL" ] && [ -n "$USQUE_NAME" ]; then
      command -v unzip >/dev/null 2>&1 || die "Для распаковки usque нужен unzip."
      fsr_ensure_run_dir
      TMP_U="$(mktemp -d "$FSR_RUN/usque-dl.XXXXXX" 2>/dev/null || printf '%s/usque-dl.%s' "$FSR_RUN" "$$")"
      mkdir -p "$TMP_U"
      chmod 700 "$TMP_U"
      fsr_curl "$USQUE_URL" -o "$TMP_U/$USQUE_NAME"

      # Fail-closed SHA-256 verification against official release checksums.txt
      SHA_OK=0
      if [ -n "$SUMS_URL" ] && command -v sha256sum >/dev/null 2>&1; then
        if fsr_curl "$SUMS_URL" -o "$TMP_U/checksums.txt" 2>/dev/null; then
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
          # Packages and optional components may have consumed flash
          # since preflight. Account for a second copy on upgrades.
          _usq_kb="$(wc -c < "$TMP_U/usque" | awk '{print int($1/1024)+1}')"
          [ "$(install_free_kb "$INSTALL_DISK")" -ge "$((_usq_kb+2048))" ] ||
            { rm -rf "$TMP_U"; die "Недостаточно места для usque и панели FSR."; }
          _usq_tmp="$(mktemp "$FSR_USQUE_BIN.XXXXXX")" || { rm -rf "$TMP_U"; exit 1; }
          if ! cp "$TMP_U/usque" "$_usq_tmp" || ! chmod 755 "$_usq_tmp" ||
             ! fsr_update_usque_version "$_usq_tmp" >/dev/null ||
             ! mv -f "$_usq_tmp" "$FSR_USQUE_BIN"; then
            rm -f "$_usq_tmp"
            rm -rf "$TMP_U"
            die "Не удалось установить usque."
          fi
          # Reusing a pre-existing executable never transfers ownership.
          mark_usque_owned || die "Не удалось сохранить владельца usque."
        fi
      fi
      rm -rf "$TMP_U"
    fi
  fi
  fsr_usque_owned && [ -x "$FSR_USQUE_BIN" ] || die "Нет проверенного usque для $ARCH. Для внешнего туннеля используйте --adopt."
  fsr_ensure_run_dir
  mkdir -p "$FSR_USQUE_DIR"
  chmod 700 "$FSR_USQUE_DIR" 2>/dev/null || true
  if [ -x "$FSR_USQUE_BIN" ] && [ ! -f "$FSR_USQUE_DIR/config.json" ]; then
    echo "      Регистрирую бесплатный профиль Cloudflare WARP MASQUE (до 25 сек, до 2 попыток)..."
    for _attempt in 1 2; do
    (
      umask 077
      cd "$FSR_USQUE_DIR" || exit 1
      _reg="$FSR_RUN/usque-reg.log"
      [ ! -L "$_reg" ] && { [ ! -e "$_reg" ] || [ -f "$_reg" ]; } || exit 1
      rm -f "$_reg"
      "$FSR_USQUE_BIN" register -a </dev/null >"$_reg" 2>&1 &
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
      _reg_rc=0
      wait "$_rpid" 2>/dev/null || _reg_rc=$?
      if [ "$_w" -ge 25 ]; then echo "Registration timeout" >> "$_reg"
      elif [ "$_reg_rc" = 132 ]; then echo "SIGILL" >> "$_reg"
      elif [ "$_reg_rc" != 0 ]; then echo "Failed to register" >> "$_reg"; fi
    )
      [ -f "$FSR_USQUE_DIR/config.json" ] && break
      [ "$_attempt" = 1 ] && sleep 3
    done
    if [ -f "$FSR_USQUE_DIR/config.json" ]; then
      chmod 600 "$FSR_USQUE_DIR/config.json" 2>/dev/null || true
      echo "      Профиль WARP успешно зарегистрирован."
    else
      echo "      ВНИМАНИЕ: не удалось зарегистрировать WARP (см. $FSR_RUN/usque-reg.log). Продолжаю установку панели..."
    fi
  fi
}

echo "[4/5] WARP — $USQ_ACTION"
if [ "$TAKEOVER" = 0 ] && [ "$ADOPT" = 0 ] && [ "$PANEL_UPDATE" = 0 ]; then
  if [ "$FSR_PLATFORM" = openwrt ]; then
    mkdir -p "$FSR_SHARE/bin"
  elif [ "$PROFILE" = lite ]; then
    modprobe zram 2>/dev/null || true
  fi
  install_usque
fi

echo "[5/5] Устанавливаю панель FSR..."
for script in "$SRC_DIR/scripts/"*.sh; do
  if [ "$FSR_PLATFORM" != openwrt ] && [ "${script##*/}" = luci.sh ]; then continue; fi
  [ "${script##*/}" = build-release.sh ] || cp -f "$script" "$FSR_SCRIPTS/"
done
chmod 755 "$FSR_SCRIPTS/"*.sh
[ -x "$FSR_SCRIPTS/updater.sh" ] || die "Скрипт updater.sh не установлен."
for _dns_script in smartdns-sync.sh dns-lan.sh dnsmasq.sh; do
  [ -x "$FSR_SCRIPTS/$_dns_script" ] || die "Скрипт $_dns_script не установлен."
done
[ -x "$FSR_SCRIPTS/warp-country.sh" ] || die "Скрипт warp-country.sh не установлен."
[ -x "$FSR_SCRIPTS/warp-probe.sh" ] || die "Скрипт warp-probe.sh не установлен."
# Do not let a restrictive caller umask hide public files from uhttpd.
cp -f "$SRC_DIR/www/index.html" "$SRC_DIR/www/assets.js" "$SRC_DIR/www/i18n.js" "$SRC_DIR/www/manifest.json" "$SRC_DIR/www/favicon.svg" "$FSR_WWW/"
cp -f "$SRC_DIR/www/cgi-bin/api.cgi" "$FSR_WWW/cgi-bin/api.cgi"
fsr_panel_permissions "$FSR_WWW" || die "Не удалось установить права файлов панели."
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

for f in telegram.list youtube.list iptv.list exclude_clients.list custom.list geo_exit.list; do
  if [ ! -f "$FSR_PRESETS/$f" ] && [ -f "$SRC_DIR/etc/presets/$f" ]; then
    [ ! -L "$FSR_PRESETS/$f" ] || die "Небезопасный путь к списку $f."
    cp "$SRC_DIR/etc/presets/$f" "$FSR_PRESETS/$f" || die "Не удалось сохранить $f."
    [ "$f" != geo_exit.list ] || chmod 600 "$FSR_PRESETS/$f"
  fi
done

if [ "$NEW_CONF" = 1 ]; then
  fsr_restore_file "$FSR_BACKUP/initial/fsr.conf" "$FSR_CONF" 600 || die "Не удалось записать настройки FSR."
  fsr_set_conf MOD_D2K "$D2K_ENABLED" || die "Не удалось сохранить состояние D2K."
  fsr_load_conf
  if [ "$ROUTE_TABLE" != "$CHOSEN_RT" ]; then
    fsr_set_conf ROUTE_TABLE "$CHOSEN_RT" || die "Не удалось сохранить номер таблицы $CHOSEN_RT."
    fsr_load_conf
  fi
  [ "$ROUTE_TABLE" = "$CHOSEN_RT" ] || die "Не удалось сохранить номер таблицы $CHOSEN_RT."
fi

echo "      Применяю конфигурацию компонентов..."
if [ "$TAKEOVER" = 0 ] && [ "$PANEL_UPDATE" = 0 ] && [ -n "$EXT_DNS" ] && { [ "$FSR_PLATFORM" != openwrt ] || [ "$NEW_CONF" = 1 ]; }; then
  fsr_set_conf SMARTDNS_MODE "external"
  fsr_set_conf EXTERNAL_DNS_IP "$EXT_DNS"
fi

if [ "$TAKEOVER" = 0 ] && [ "$PANEL_UPDATE" = 0 ] && [ "$DNS_OWNER" = foreign ]; then
  (fsr_load_conf && fsr_dns_park) || die "Не удалось сохранить безопасный режим DNS."
fi

install_tunnel_hooks() {
  fsr_usque_owned && [ -d "$FSR_USQUE_DIR" ] || return 1
  for _hook in connect disconnect; do
    _path="$FSR_USQUE_DIR/on-$_hook.sh"
    [ ! -L "$_path" ] && [ ! -d "$_path" ] || return 1
    _tmp="$(mktemp "$_path.XXXXXX")" || return 1
    printf '#!/bin/sh\n# Managed by FSR\nexec "%s/routes-sync.sh" %s\n' "$FSR_SCRIPTS" "$_hook" > "$_tmp" &&
      chmod 700 "$_tmp" && mv -f "$_tmp" "$_path" || return 1
  done
}

if [ "$TAKEOVER" = 1 ]; then
  takeover_start
elif [ "$PANEL_UPDATE" = 1 ]; then
  echo "      Сохраняю настройки сети и управление внешними службами."
elif [ "$FSR_PLATFORM" = openwrt ]; then
  if [ "$ADOPT" = 1 ]; then
    : > "$FSR_ETC/adopt"
  elif fsr_usque_owned; then
    install_tunnel_hooks
  fi
  "$FSR_INIT" enable
elif [ "$ADOPT" = "1" ]; then
  # Only an explicit adoption relinquishes an earlier ownership claim.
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
fi

# Upgrade the previous FSR wrapper as well. Never patch an adopted service.
if [ "$TAKEOVER" = 0 ] && [ "$FSR_PLATFORM" = keenetic_entware ] && fsr_usque_owned; then
  _start=0
  [ -x /opt/etc/init.d/S97usque ] || _start=1
  install_tunnel_hooks
  fsr_restore_file "$SRC_DIR/etc/init.d/S97usque" /opt/etc/init.d/S97usque 755
  if [ "$_start" = 1 ] && [ "$PANEL_UPDATE" = 0 ] && [ -s "$FSR_USQUE_DIR/config.json" ]; then
    /opt/etc/init.d/S97usque start
  fi
elif [ "$PANEL_UPDATE" = 1 ] && [ "$FSR_PLATFORM" = openwrt ] && fsr_usque_owned; then
  install_tunnel_hooks
fi

fsr_load_conf
"$FSR_INIT" restart
if [ "$TAKEOVER" = 1 ]; then
  fsr_pid_running "$FSR_PID" panel && fsr_pid_running "$USQ_PID" usque || die "Проверка панели или S97usque после перехода не прошла."
  trap 'fsr_update_unlock' 0
  echo "[FSR] S97usque под управлением FSR."
elif [ "$FSR_PLATFORM" = openwrt ]; then
  sleep 1
  fsr_pid_running "$FSR_PID" panel || die "Не удалось запустить панель. Проверьте logread и порт $FSR_PORT."
fi

# Only opt into local DNS on a fresh install. Package installation alone
# proves neither process ownership nor a listener on our private UDP port.
# Run after the init restart so its stop phase cannot undo this first start.
if [ "$SMART_LOCAL" = 1 ]; then
  _sd="$FSR_SCRIPTS/smartdns-sync.sh"
  if [ "$(fsr_smartdns_state)" = free ] && "$_sd" test-start &&
     [ "$(fsr_smartdns_state)" = owned ]; then
    if ! (fsr_set_conf SMARTDNS_MODE local && fsr_set_conf MOD_SMARTDNS 1); then
      "$_sd" stop || die "Не удалось остановить локальный SmartDNS."
      die "Не удалось настроить SmartDNS."
    fi
    if "$_sd" reconcile; then
      echo "      SmartDNS запущен, DNS локальной сети направлен на порт $(fsr_smartdns_port)."
    else
      echo "[FSR] SmartDNS запущен, перехват DNS не подтверждён. Повторная проверка пройдёт автоматически." >&2
    fi
  else
    if fsr_pid_running "$FSR_RUN/smartdns.pid" smartdns; then
      "$_sd" stop || die "Не удалось остановить локальный SmartDNS."
    fi
    echo "[FSR] Внимание: SmartDNS установлен, но запуск не подтверждён. Сохраняю текущий DNS." >&2
  fi
fi

if [ "$FSR_PLATFORM" = openwrt ]; then
  . "$FSR_SCRIPTS/luci.sh"
  fsr_luci_sync "$FSR_PORT" "$SRC_DIR/etc/luci" || die "Не удалось установить пункт FSR в LuCI."
fi

echo ""
echo "=============================================="
echo "  Веб-панель FSR запущена!"
echo "  Панель (ПК и телефон): http://$LAN_IP:$FSR_PORT"
echo "  CLI управление       : fsr status | selfcheck | backup | rollback"
echo "  Полное удаление      : sh $FSR_SHARE/uninstall.sh"
echo "=============================================="
