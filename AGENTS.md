# AGENTS.md — Инструкции для Codex при работе с FSR

Этот репозиторий — **FSR (Free Smart Router)** для роутеров Keenetic / Netcraze (Entware).

## 1. Рабочий процесс (GitHub)
- **Никогда не пушь напрямую в `main`** — всегда создавай отдельную ветку (`feat/...`, `fix/...`, `exp/...`) и открывай Pull Request.
- Перед открытием PR убедись, что локально и в CI проходят все проверки:
  ```sh
  sh tests/run-tests.sh
  busybox sh tests/run-tests.sh
  shellcheck -s sh -S error install.sh uninstall.sh bin/fsr etc/init.d/S96fsr scripts/*.sh www/cgi-bin/api.cgi tests/*.sh
  ```
- Окончания строк во всех файлах — строго **LF (`\n`)**.

## 2. Жёсткие технические ограничения роутера (Keenetic / Entware)
- **Никакого Python** в основном коде роутера (только POSIX `sh`, BusyBox, `awk`, `jq`, `curl`, `lighttpd`).
- **Entware `jq` собран БЕЗ Oniguruma:** ЗАПРЕЩЕНО использовать `test()`, `match()`, `sub()`, `gsub()` в `jq`-выражениях!
- **Совместимость `awk`:** избегай `{m,n}` квантификаторов в `awk` (должно работать и в `mawk 1.3.4`, и в `BusyBox awk`).
- **Веб-панель (`www/index.html`):** строго 100% офлайн — никаких внешних CDN/шрифтов/скриптов.
- **Безопасность UI:** никаких inline `onclick="fn('${esc(...)}')"` в динамически рендерящихся списках — используй `data-act` + делегированный `addEventListener`.
- **Безопасность конфигов:** `fsr.conf` читается только через `fsr_load_conf` (никаких `. "$FSR_CONF"`).
- **Сетевые мутации в `api.cgi`:** любая опасная сетевая правка должна проходить через `require_checkpoint_and_arm` и честно возвращать `{"ok":false,"error":...}` при сбое.
- **Изоляция чужих служб:** никогда не трогать чужой `S80lighttpd`, `/opt/etc/smartdns`, `S38smartdns`, D2K и внешний AdGuard Home.

## 3. Структура задач для отдельных веток
- `feat/i18n` — офлайн-локализация веб-панели (`www/i18n.js`: `ru`, `en`, `zh`, `ar` с поддержкой `dir="rtl"` для арабского).
- `feat/openwrt` — платформенный адаптер `scripts/platform.sh` (`nftables`, `uhttpd`, `procd`, `uci`/`dnsmasq`).
- `exp/warp-migration` — отдельный лёгкий Go CLI-эксперимент в папке `tools/warp-cli/` с QUIC Connection Migration (`arm64`, `armv7`, `mipsle`, `mips`).
- `bot/` (или отдельный репо `fsr-bot`) — Telegram-бот поддержки для чата.
