# Сторонние компоненты и первоисточники

Проект **FSR** представляет собой лёгкий оркестратор и веб-панель управления для роутеров Keenetic / Netcraze (Entware).
Установщик `install.sh` при необходимости загружает `usque` с проверкой SHA-256. На 32-битных MIPS используется сборка FSR из официального исходного кода. D2K и SmartDNS используются при наличии в системе. У дополнительного клиента `warp-cli` отдельная сборка и набор зависимостей.

1. **D2K (Dynamic2Keenetic)**
   - Автор: **Necronicle**
   - Репозиторий: <https://github.com/necronicle/d2k>
   - Лицензия: MIT (до коммита `f0c91ff3`) / `LicenseRef-D2K-PL-1.0` для новых компонентов D2K.
   - Роль в FSR: динамический автоподбор стратегий обхода DPI на уровне ядра (NFQUEUE).

2. **usque**
   - Автор: **Diniboy1123**
   - Репозиторий: <https://github.com/Diniboy1123/usque>
   - Лицензия: MIT
   - Для `mipsle` и `mips` FSR собирает [v5.0.0](https://github.com/Diniboy1123/usque/tree/671805cc9fd54748ace416710c886d556fb33bd0) с `GOMIPS=softfloat`. Текст лицензии прилагается в `LICENSE-usque.txt`.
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
   - Панель использует `procd` и отдельный экземпляр `uhttpd`. Для маршрутизации нужны `ip` и `nftables`. Недостающие зависимости устанавливаются через `opkg` или `apk`.

8. **[warp-cli](tools/warp-cli/README.md)**

   При сборке клиент использует код из [usque](https://github.com/Diniboy1123/usque), [connect-ip-go](https://github.com/Diniboy1123/connect-ip-go), [quic-go](https://github.com/quic-go/quic-go), [ovpn](https://github.com/gen2brain/ovpn) и [wireguard-go](https://git.zx2c4.com/wireguard-go/) под лицензией MIT, [gVisor](https://github.com/google/gvisor) под Apache-2.0 и [mipstack](https://github.com/MetaCubeX/mipstack/tree/9a80a07eaeb9) под MPL-2.0. Исходники mipstack используются без изменений и доступны по этой ссылке. Для ovpn v0.1.1 включены [исходный код и описание изменений](tools/warp-cli/third_party/ovpn/FSR.md) для настройки TLS, передачи параметров OpenVPN и диагностики. Версии перечислены в [go.mod](tools/warp-cli/go.mod). Цель `make all` включает тексты лицензий в файл `LICENSES-warp-cli.txt` для распространения вместе с бинарниками.

   [VPN Gate](https://www.vpngate.net/) предоставляет каталог временных узлов. FSR не поставляет профили VPN Gate, ключи WireGuard или данные доступа к прокси.
