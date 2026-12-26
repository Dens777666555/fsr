# Сторонние компоненты и первоисточники

Проект **FSR** представляет собой лёгкий оркестратор и веб-панель управления для роутеров Keenetic / Netcraze (Entware).
FSR **не включает** и **не форкает** исходный код перечисленных ниже проектов — установщик `install.sh` при необходимости загружает только официальный релиз `usque` (с обязательной проверкой `SHA-256`), а D2K и SmartDNS подхватывает при их наличии в системе.

1. **D2K (Dynamic2Keenetic)**
   - Автор: **Necronicle**
   - Репозиторий: <https://github.com/necronicle/d2k>
   - Лицензия: MIT (до коммита `f0c91ff3`) / `LicenseRef-D2K-PL-1.0` для новых компонентов D2K.
   - Роль в FSR: динамический автоподбор стратегий обхода DPI на уровне ядра (NFQUEUE).

2. **usque**
   - Автор: **Diniboy1123**
   - Репозиторий: <https://github.com/Diniboy1123/usque>
   - Лицензия: MIT
   - Роль в FSR: свободный клиент Cloudflare WARP MASQUE (HTTP/3 и HTTP/2) без платных подписок и сторонних VPS.

3. **SmartDNS**
   - Автор: **pymumu**
   - Репозиторий: <https://github.com/pymumu/smartdns>
   - Лицензия: GPL-3.0
   - Роль в FSR: опциональный локальный DNS-сервер (а также ориентир по информативности мониторинга, вдохновлённый `shurshick/SmartDNS_Manager`).

4. **Системные пакеты Entware**
   - `lighttpd`, `lighttpd-mod-cgi`, `jq`, `curl`, `ca-bundle` — устанавливаются штатно из репозитория Entware (`opkg`).

5. **[Opera Proxy](https://github.com/Alexey71/opera-proxy)** (MIT)
   - Опциональный локальный HTTP- или SOCKS5-прокси. Устанавливается отдельно по запросу пользователя из GitHub Releases или вручную. Код и бинарник Opera Proxy в FSR не входят.

6. **[hev-socks5-tunnel](https://github.com/heiher/hev-socks5-tunnel)** (MIT)
   - Опциональный пакет `opkg` для интерфейса `opera0`. Исходники и бинарник не входят в FSR.

7. **Системные пакеты OpenWrt**
   - Панель использует `procd` и отдельный экземпляр `uhttpd`. Для маршрутизации нужны `ip` и `nftables`. Недостающие зависимости устанавливаются через `opkg`.
