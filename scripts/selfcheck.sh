#!/bin/sh
# FSR live self-check (15 read-only checks, outputs TSV->JSON with --json, NO jq regex!)
PATH=/opt/sbin:/opt/bin:/usr/sbin:/usr/bin:/sbin:/bin
export PATH

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
. "${FSR_LIB:-$SCRIPT_DIR/lib.sh}"
fsr_load_conf

IFACE="${USQUE_IFACE:-usque0}"
TABLE="${ROUTE_TABLE:-199}"
LAN="${LAN_IFACE:-$FSR_LAN_DEFAULT}"

fsr_ensure_run_dir
TMP_TSV="$FSR_RUN/selfcheck.$$.tsv"
: > "$TMP_TSV"
chmod 600 "$TMP_TSV" 2>/dev/null || true
trap 'rm -f "$TMP_TSV"' EXIT INT TERM

add_check() {
  _id="$1"
  _st="$2"
  _title="$(printf '%s' "$3" | tr '\t\r\n' '   ')"
  _detail="$(printf '%s' "$4" | tr '\t\r\n' '   ')"
  _what="$(printf '%s' "$5" | tr '\t\r\n' '   ')"
  printf '%s\t%s\t%s\t%s\t%s\n' "$_id" "$_st" "$_title" "$_detail" "$_what" >> "$TMP_TSV"
}

# 1. panel — Веб-панель FSR
panel_pid=""
if fsr_pid_running "$FSR_PID" panel; then panel_pid="$_fsr_pid"; fi
if [ -n "$panel_pid" ]; then
  add_check "panel" "ok" "Веб-панель FSR" "$FSR_HTTPD pid $panel_pid, порт $FSR_PORT" "Процесс $FSR_HTTPD панели FSR запущен и слушает LAN"
else
  add_check "panel" "fail" "Веб-панель FSR" "процесс не найден" "Процесс $FSR_HTTPD панели FSR запущен и слушает LAN"
fi

# 2. usque_proc — require the selected managed client, not a stray PID.
usque_pid="$(fsr_warp_process_pid)"
client="usque (MASQUE)"
if [ "$USQUE_TRANSPORT" = awg ] && fsr_usque_managed; then
  client="warp-cli (AWG)"
  fsr_awg_running || usque_pid=""
elif fsr_warp_cli_running; then client="warp-cli (MASQUE)"; fi
if [ -n "$usque_pid" ]; then
  add_check "usque_proc" "ok" "Процесс WARP" "$client · pid $usque_pid" "Клиент Cloudflare WARP запущен"
else
  add_check "usque_proc" "fail" "Процесс WARP" "$client · не запущен" "Клиент Cloudflare WARP запущен"
fi

# 3. usque_iface — Интерфейс usque0
usque_up=0
if ip link show "$IFACE" 2>/dev/null | grep -q 'UP'; then
  usque_up=1
  _uip="$(ip -4 addr show "$IFACE" 2>/dev/null | awk '/inet / {print $2; exit}')"
  add_check "usque_iface" "ok" "Интерфейс $IFACE" "${_uip:-поднят}" "Туннельный интерфейс поднят и получил адрес"
else
  add_check "usque_iface" "fail" "Интерфейс $IFACE" "интерфейс отсутствует" "Туннельный интерфейс поднят и получил адрес"
fi

# 4. routes — Маршруты туннеля (table 199)
ROUTE_IFACE="$(fsr_route_iface)"
rules_cnt="$(ip rule show 2>/dev/null | awk -v t="$TABLE" '
  $1=="1500:" || $1=="1510:" {
    for(i=2;i<NF;i++) if (($i=="lookup" || $i=="table") && $(i+1)==t) {n++; break}
  } END {print n+0}')"
has_def=0
fsr_route_active "$ROUTE_IFACE" && has_def=1
if [ "$has_def" = "1" ] && [ "$rules_cnt" -gt 0 ] 2>/dev/null; then
  add_check "routes" "ok" "Маршруты туннеля (table $TABLE)" "$rules_cnt правил, default dev $ROUTE_IFACE" "Подсети YouTube/IPTV/Telegram направляются в туннель, остальной трафик идёт напрямую"
elif [ "$usque_up" = "1" ]; then
  add_check "routes" "warn" "Маршруты туннеля (table $TABLE)" "$rules_cnt правил, default=$has_def" "Подсети YouTube/IPTV/Telegram направляются в туннель, остальной трафик идёт напрямую"
else
  add_check "routes" "fail" "Маршруты туннеля (table $TABLE)" "туннель выключен ($rules_cnt правил)" "Подсети YouTube/IPTV/Telegram направляются в туннель, остальной трафик идёт напрямую"
fi

# 5. firewall — Правила FORWARD/NAT
fwd_ok=0
nat_ok=0
if [ "$FSR_PLATFORM" = openwrt ]; then
  _nft="$(nft list table inet fsr_masque 2>/dev/null | grep -F "oifname \"$ROUTE_IFACE\"" || true)"
  printf '%s\n' "$_nft" | grep -Fq 'comment "fsr-masque-forward"' && fwd_ok=1
  printf '%s\n' "$_nft" | grep -Fq 'comment "fsr-masque-nat"' && nat_ok=1
else
  (iptables -C FORWARD -i "$LAN" -o "$ROUTE_IFACE" -m comment --comment "usque-masque" -j ACCEPT 2>/dev/null || \
   iptables -C FORWARD -i "$LAN" -o "$ROUTE_IFACE" -m comment --comment "fsr-masque" -j ACCEPT 2>/dev/null) && fwd_ok=1
  (iptables -t nat -C POSTROUTING -o "$ROUTE_IFACE" -m comment --comment "usque-masque" -j MASQUERADE 2>/dev/null || \
   iptables -t nat -C POSTROUTING -o "$ROUTE_IFACE" -m comment --comment "fsr-masque" -j MASQUERADE 2>/dev/null) && nat_ok=1
fi
_fw_detail="FORWARD $([ "$fwd_ok" = 1 ] && echo 'OK' || echo 'НЕТ'), NAT $([ "$nat_ok" = 1 ] && echo 'OK' || echo 'НЕТ')"
if [ "$fwd_ok" = "1" ] && [ "$nat_ok" = "1" ]; then
  add_check "firewall" "ok" "Правила FORWARD/NAT" "$_fw_detail" "Пакеты из LAN разрешены в туннель и маскируются"
else
  add_check "firewall" "fail" "Правила FORWARD/NAT" "$_fw_detail" "Пакеты из LAN разрешены в туннель и маскируются"
fi

# 6. warp_trace — Выход через Cloudflare WARP
if [ "$usque_up" = "1" ] && command -v curl >/dev/null 2>&1; then
  _trace="$(fsr_warp_trace "$IFACE")" || _trace=""
  fsr_cache_warp_trace "$IFACE" "$_trace" || true
  _warp="$(printf '%s\n' "$_trace" | tr -d '\r' | awk -F= '/^warp=/ {print $2; exit}')"
  USQUE_LOC=""; USQUE_COLO=""
  fsr_read_warp_trace "$IFACE" || true
  if [ "$_warp" = "on" ] || [ "$_warp" = "plus" ]; then
    add_check "warp_trace" "ok" "Выход через Cloudflare WARP" "warp=$_warp, colo=${USQUE_COLO:-?}, loc=${USQUE_LOC:-?}" "Запрос через туннель реально выходит в сеть Cloudflare"
  elif [ -n "$_trace" ]; then
    add_check "warp_trace" "warn" "Выход через Cloudflare WARP" "warp=${_warp:-нет}, colo=${USQUE_COLO:-?}, loc=${USQUE_LOC:-?}" "Запрос через туннель реально выходит в сеть Cloudflare"
  else
    add_check "warp_trace" "fail" "Выход через Cloudflare WARP" "нет ответа от cloudflare.com" "Запрос через туннель реально выходит в сеть Cloudflare"
  fi
else
  add_check "warp_trace" "skip" "Выход через Cloudflare WARP" "туннель не поднят" "Запрос через туннель реально выходит в сеть Cloudflare"
fi

# 7. youtube — YouTube через туннель
if fsr_warp_link_up "$ROUTE_IFACE" && command -v curl >/dev/null 2>&1; then
  _res="$(curl -q --noproxy '*' --interface "$ROUTE_IFACE" -s -o /dev/null -w '%{http_code} %{time_total}' -m 5 https://www.youtube.com/generate_204 2>/dev/null || echo '000 0')"
  _yt_code="$(printf '%s' "$_res" | awk '{print $1}')"
  _yt_ms="$(printf '%s' "$_res" | awk '{printf "%d", ($2 + 0) * 1000}')"
  if [ "$_yt_code" = "204" ]; then
    if [ "$_yt_ms" -gt 1500 ] 2>/dev/null; then
      add_check "youtube" "warn" "YouTube через туннель" "HTTP 204 за ${_yt_ms} мс (медленно)" "Видеосервер Google отвечает через выбранный туннель"
    else
      add_check "youtube" "ok" "YouTube через туннель" "HTTP 204 за ${_yt_ms} мс" "Видеосервер Google отвечает через выбранный туннель"
    fi
  else
    add_check "youtube" "fail" "YouTube через туннель" "HTTP $_yt_code (${_yt_ms} мс)" "Видеосервер Google отвечает через выбранный туннель"
  fi
else
  add_check "youtube" "skip" "YouTube через туннель" "туннель не поднят" "Видеосервер Google отвечает через выбранный туннель"
fi

# 8. wan_direct — Прямой интернет (Fail-Open)
if command -v curl >/dev/null 2>&1; then
  _wcode="$(curl -s -o /dev/null -w '%{http_code}' -m 5 https://ya.ru 2>/dev/null || echo '000')"
  case "$_wcode" in
    200|301|302) add_check "wan_direct" "ok" "Прямой интернет (Fail-Open)" "HTTP $_wcode" "Обычный интернет работает напрямую — при падении туннеля сеть не пропадёт" ;;
    *) add_check "wan_direct" "fail" "Прямой интернет (Fail-Open)" "HTTP $_wcode" "Обычный интернет работает напрямую — при падении туннеля сеть не пропадёт" ;;
  esac
else
  add_check "wan_direct" "skip" "Прямой интернет (Fail-Open)" "curl недоступен" "Обычный интернет работает напрямую — при падении туннеля сеть не пропадёт"
fi

# 9. dns — DNS-резолв
_dns_target="127.0.0.1"
_dns_label="через роутер"
fsr_dns_effective
_sd_p="$(fsr_smartdns_port)"
if [ "$FSR_DNS_STATE" = foreign ]; then
  add_check "dns" "warn" "Внешний DNS" "external: $_sd_p" "Порт занят сторонней службой. FSR не управляет этим резолвером."
elif [ "$SMARTDNS_MODE" = local ]; then
  _what_dns="Реальный DNS-ответ на запрос example.com через 127.0.0.1:$_sd_p"
  if [ "$FSR_DNS_STATE" = owned ] && fsr_smartdns_answer; then
    add_check "dns" "ok" "Локальный SmartDNS" "127.0.0.1:$_sd_p · DNS OK" "$_what_dns"
  else
    add_check "dns" "fail" "Локальный SmartDNS" "не отвечает на 127.0.0.1:$_sd_p" "$_what_dns"
  fi
else
  if [ -n "$EXTERNAL_DNS_IP" ]; then
    _dns_target="$EXTERNAL_DNS_IP"
    _dns_label="через $EXTERNAL_DNS_IP (внешний DNS)"
  fi
  if command -v nslookup >/dev/null 2>&1; then
    if fsr_dns_run nslookup youtube.com "$_dns_target" >/dev/null 2>&1; then
      add_check "dns" "ok" "DNS-резолв" "$_dns_label" "Имена сайтов успешно разрешаются через активный DNS"
    else
      add_check "dns" "fail" "DNS-резолв" "ошибка ответа ($_dns_label)" "Имена сайтов успешно разрешаются через активный DNS"
    fi
  elif command -v curl >/dev/null 2>&1; then
    if curl -sI -m 3 https://www.youtube.com >/dev/null 2>&1; then
      add_check "dns" "ok" "DNS-резолв" "через системный резолвер" "Имена сайтов успешно разрешаются через активный DNS"
    else
      add_check "dns" "fail" "DNS-резолв" "ошибка резолва" "Имена сайтов успешно разрешаются через активный DNS"
    fi
  else
    add_check "dns" "skip" "DNS-резолв" "nslookup недоступен" "Имена сайтов успешно разрешаются через активный DNS"
  fi
fi

# 10. d2k_proc — D2K движок
_has_d2k=0
_d2kd=""; _d2kc=""
if fsr_d2k_present; then
  _has_d2k=1
  _d2kd="$(pidof d2kd 2>/dev/null | awk '{print $1}')"
  _d2kc="$(pidof d2kc 2>/dev/null | awk '{print $1}')"
  _d2k_ver="$(cat /opt/d2k/release-id 2>/dev/null | tr -d '\r\n' || echo '')"
  if [ -z "$_d2k_ver" ] && [ "$FSR_PLATFORM" = openwrt ]; then
    _d2k_ver="$(fsr_pkg_version d2k)" || _d2k_ver=""
  fi
  _d2k_mode="$(awk -F= '/^MODE=/ {print $2; exit}' /opt/d2k/config 2>/dev/null | tr -d '\r\n' || echo 'off')"
fi
if [ "$_has_d2k" = 0 ]; then
  add_check "d2k_proc" "skip" "D2K движок" "D2K не установлен" "Процессы d2kd (датапат) и d2kc (контроллер) работают"
elif [ -n "$_d2kd" ] && [ -n "$_d2kc" ]; then
  add_check "d2k_proc" "ok" "D2K движок" "${_d2k_ver:-работает}, режим ${_d2k_mode:-apply}" "Процессы d2kd (датапат) и d2kc (контроллер) работают"
elif [ "$MOD_D2K" = "0" ]; then
  add_check "d2k_proc" "skip" "D2K движок" "отключён пользователем" "Процессы d2kd (датапат) и d2kc (контроллер) работают"
else
  add_check "d2k_proc" "fail" "D2K движок" "остановлен (d2kd=${_d2kd:-нет}, d2kc=${_d2kc:-нет})" "Процессы d2kd (датапат) и d2kc (контроллер) работают"
fi

# 11. d2k_live — Свежесть данных D2K
if fsr_d2k_live; then
  _now="$(date +%s 2>/dev/null || echo 0)"
  _mt="$(date -r /tmp/d2k/live.json +%s 2>/dev/null || stat -c %Y /tmp/d2k/live.json 2>/dev/null || echo 0)"
  _age="$(( _now - _mt ))"
  [ "$_age" -lt 0 ] 2>/dev/null && _age=0
  if [ "$_age" -lt 30 ] 2>/dev/null; then
    add_check "d2k_live" "ok" "Свежесть данных D2K" "обновлено ${_age} с назад" "Движок регулярно обновляет живую сводку подборов"
  elif [ "$_age" -lt 120 ] 2>/dev/null; then
    add_check "d2k_live" "warn" "Свежесть данных D2K" "обновлено ${_age} с назад" "Движок регулярно обновляет живую сводку подборов"
  else
    add_check "d2k_live" "fail" "Свежесть данных D2K" "устарел (${_age} с назад)" "Движок регулярно обновляет живую сводку подборов"
  fi
elif [ "$_has_d2k" = 0 ]; then
  add_check "d2k_live" "skip" "Свежесть данных D2K" "D2K не установлен" "Движок регулярно обновляет живую сводку подборов"
elif [ "$MOD_D2K" = "0" ]; then
  add_check "d2k_live" "skip" "Свежесть данных D2K" "D2K отключён" "Движок регулярно обновляет живую сводку подборов"
else
  add_check "d2k_live" "warn" "Свежесть данных D2K" "нет /tmp/d2k/live.json" "Движок регулярно обновляет живую сводку подборов"
fi

# 12. telegram — Telegram
if [ "$MOD_TELEGRAM" = "0" ]; then
  add_check "telegram" "skip" "Telegram" "отключён пользователем" "Трафик к дата-центрам Telegram идёт выбранным способом"
elif [ "$TG_BACKEND" = "d2ktg" ]; then
  _tg_pid="$(pidof d2ktg 2>/dev/null | awk '{print $1}')"
  if [ -n "$_tg_pid" ]; then
    add_check "telegram" "ok" "Telegram" "через d2ktg (pid $_tg_pid)" "Трафик к дата-центрам Telegram идёт выбранным способом"
  else
    add_check "telegram" "fail" "Telegram" "d2ktg не запущен" "Трафик к дата-центрам Telegram идёт выбранным способом"
  fi
else
  _tg_rules="$(ip rule show 2>/dev/null | awk '/^1510:/ {n++} END {print n + 0}')"
  if [ "${_tg_rules:-0}" -gt 0 ] 2>/dev/null; then
    add_check "telegram" "ok" "Telegram" "$_tg_rules подсетей DC через $IFACE" "Трафик к дата-центрам Telegram идёт выбранным способом"
  else
    add_check "telegram" "warn" "Telegram" "нет правил 1510 для $IFACE" "Трафик к дата-центрам Telegram идёт выбранным способом"
  fi
fi

# 13. memory — Свободная память
_mem_avail="$(awk '/^MemAvailable:/ { printf "%d", int($2 / 1024); exit }' /proc/meminfo 2>/dev/null || echo 0)"
_mem_total="$(awk '/^MemTotal:/ { printf "%d", int($2 / 1024); exit }' /proc/meminfo 2>/dev/null || echo 0)"
if [ "$_mem_avail" -ge 64 ] 2>/dev/null; then
  add_check "memory" "ok" "Свободная память" "${_mem_avail} МБ из ${_mem_total}" "Роутеру хватает ОЗУ для всех модулей"
elif [ "$_mem_avail" -ge 32 ] 2>/dev/null; then
  add_check "memory" "warn" "Свободная память" "${_mem_avail} МБ из ${_mem_total} (мало)" "Роутеру хватает ОЗУ для всех модулей"
else
  add_check "memory" "fail" "Свободная память" "${_mem_avail} МБ из ${_mem_total} (критично)" "Роутеру хватает ОЗУ для всех модулей"
fi

# 14. conntrack — Таблица соединений
_ct_cur="$(cat /proc/sys/net/netfilter/nf_conntrack_count 2>/dev/null || echo 0)"
_ct_max="$(cat /proc/sys/net/netfilter/nf_conntrack_max 2>/dev/null || echo 1)"
[ "${_ct_max:-0}" -gt 0 ] 2>/dev/null || _ct_max=1
_ct_pct="$(( _ct_cur * 100 / _ct_max ))"
if [ "$_ct_pct" -lt 70 ] 2>/dev/null; then
  add_check "conntrack" "ok" "Таблица соединений" "${_ct_cur} / ${_ct_max} (${_ct_pct}%)" "Таблица соединений не переполнена"
elif [ "$_ct_pct" -lt 90 ] 2>/dev/null; then
  add_check "conntrack" "warn" "Таблица соединений" "${_ct_cur} / ${_ct_max} (${_ct_pct}%)" "Таблица соединений не переполнена"
else
  add_check "conntrack" "fail" "Таблица соединений" "${_ct_cur} / ${_ct_max} (${_ct_pct}%)" "Таблица соединений не переполнена"
fi

# 15. temp — Температура
_temp="$(fsr_read_temp_c)"
if [ "${_temp:-0}" -le 0 ] 2>/dev/null; then
  add_check "temp" "skip" "Температура" "датчик недоступен" "Процессор роутера не перегревается"
elif [ "$_temp" -lt 75 ] 2>/dev/null; then
  add_check "temp" "ok" "Температура" "${_temp} °C" "Процессор роутера не перегревается"
elif [ "$_temp" -lt 90 ] 2>/dev/null; then
  add_check "temp" "warn" "Температура" "${_temp} °C (высокая)" "Процессор роутера не перегревается"
else
  add_check "temp" "fail" "Температура" "${_temp} °C (перегрев)" "Процессор роутера не перегревается"
fi

_p_ok="$(awk -F'\t' '$2=="ok"{c++} END{print c+0}' "$TMP_TSV")"
_p_warn="$(awk -F'\t' '$2=="warn"{c++} END{print c+0}' "$TMP_TSV")"
_p_fail="$(awk -F'\t' '$2=="fail"{c++} END{print c+0}' "$TMP_TSV")"
fsr_log "selfcheck: ${_p_ok} ok / ${_p_warn} warn / ${_p_fail} fail"

_ts="$(date '+%H:%M:%S' 2>/dev/null || echo '00:00:00')"
_epoch="$(date +%s 2>/dev/null || echo 0)"
_json_out="$(jq -Rs --arg ts "$_ts" --argjson epoch "${_epoch:-0}" --argjson rules "${rules_cnt:-0}" '
  split("\n")
  | map(select(length > 0) | split("\t") | {id: .[0], status: .[1], title: .[2], detail: .[3], what: .[4]}
      | if .id == "routes" then .rules_count = $rules else . end)
  | {
      ok: (map(select(.status == "fail")) | length == 0),
      ts: $ts,
      epoch: $epoch,
      total: length,
      passed: (map(select(.status == "ok")) | length),
      warned: (map(select(.status == "warn")) | length),
      failed: (map(select(.status == "fail")) | length),
      checks: .
    }
' < "$TMP_TSV")"
printf '%s\n' "$_json_out" > /tmp/fsr-last-selfcheck.json.tmp.$$ && mv /tmp/fsr-last-selfcheck.json.tmp.$$ /tmp/fsr-last-selfcheck.json

if [ "${1:-}" = "--json" ]; then
  printf '%s\n' "$_json_out"
else
  echo "FSR selfcheck (${_p_ok} ok / ${_p_warn} warn / ${_p_fail} fail):"
  awk -F'\t' '{
    mark = "[--]";
    if ($2 == "ok") mark = "[OK]";
    else if ($2 == "warn") mark = "[!!]";
    else if ($2 == "fail") mark = "[XX]";
    printf "  %s %-30s — %s\n", mark, $3, $4;
  }' "$TMP_TSV"
fi
