# warp-cli

Однократная проверка выхода Cloudflare WARP через MASQUE CONNECT-IP. Команда открывает туннель, запрашивает Cloudflare trace внутри него, печатает результат и закрывает соединение. Работает без root, системного TUN, GUI и изменений маршрутов. Начиная с FSR v0.4.0, установленную утилиту можно вызвать из панели для разовой проверки.

## Быстрый старт

Нужны Go 1.27.5 или новее, системные корневые сертификаты и зарегистрированный профиль потребительского WARP из [usque](https://github.com/Diniboy1123/usque#registration). Для нового профиля используйте `usque register` за пределами репозитория. Храните JSON с правами только для владельца, например `0600` в Linux. Не публикуйте его в логах и отчётах.

Из корня FSR выполните следующие команды.

```sh
cd tools/warp-cli
go build -o warp-cli .
./warp-cli -config "$HOME/.config/usque/config.json"
```

По умолчанию читается `./config.json`. CLI открывает его только для чтения. Нужны `private_key`, `endpoint_pub_key`, `ipv4`, `endpoint_v4`. Для TCP можно задать `endpoint_h2_v4` (по умолчанию `162.159.198.2`, как в [usque](https://github.com/Diniboy1123/usque/wiki/HTTP-2-support)). Адреса указываются без порта. Обе сессии используют порт 443 и обязательную сверку ключа сервера с профилем.

Пример вывода локального стенда с донором

```text
transport=h3 migrated=true loc=NL colo=AMS warp=on
```

`loc` — код страны по данным Cloudflare. `colo` — узел Cloudflare, обработавший запрос. Для проверки заданной страны используйте `-expect NL`. При несовпадении команда выводит фактические значения и завершается с ненулевым кодом. Ответ с отсутствующими или некорректными полями, а также без `warp=on` или `warp=plus`, считается ошибкой. Адрес выхода и полный ответ trace не печатаются.

## Режимы

```sh
cfg="$HOME/.config/usque/config.json"
./warp-cli -config "$cfg" -transport h3
./warp-cli -config "$cfg" -transport h2
./warp-cli -config "$cfg" -donor 127.0.0.1:1080 -expect NL -timeout 20s
```

- `-transport auto` по умолчанию начинает с HTTP/3 через QUIC. При ошибке соединения или передачи данных пробует HTTP/2 через TCP один раз. Причина перехода выводится в stderr. Ошибка привязки ключа, отклонённый результат trace или несовпадение страны останавливают проверку.
- `-transport h3` и `-transport h2` принудительно выбирают один транспорт.
- `-timeout` ограничивает каждую попытку целиком, включая trace. По умолчанию 15 секунд на попытку, до 30 секунд в режиме авто.
- `-donor IPv4:порт` требует доступного SOCKS5 с UDP ASSOCIATE без аутентификации. В примере предполагается уже запущенный локальный донор. Поддерживаются IPv4, адрес релея на том же IP или `0.0.0.0` и нефрагментированные датаграммы. Используйте доверенный сервер. Он видит ваш IP, адрес WARP и служебный обмен в зашифрованном канале.
- При `-donor` режим авто ограничивается HTTP/3. Сочетание с `-transport h2` отклоняется. Если прямая связь с тем же endpoint по UDP недоступна или сервер запрещает миграцию, команда завершится с ошибкой.

## Как проверяется перенос

По схеме [WARP exit region](https://github.com/GeorgeXie2333/usque-app/blob/main/docs/WARP_EXIT_REGION.md) через донор устанавливается QUIC-сессия и открывается CONNECT-IP. Затем [quic-go](https://quic-go.net/docs/quic/connection-migration/) добавляет прямой UDP-путь к тому же endpoint, проверяет его и переключает на него существующее соединение. Клиент закрывает управляющее TCP-соединение SOCKS5 и UDP-сокет релея до передачи IP-трафика.

В обоих режимах [mipstack](https://github.com/MetaCubeX/mipstack/tree/9a80a07eaeb9) передаёт TCP-пакеты только через [CONNECT-IP](https://github.com/Diniboy1123/connect-ip-go/tree/780f1c005fe0). Запрос к [Cloudflare trace](https://one.one.one.one/cdn-cgi/trace) идёт на `1.1.1.1:443` с обычной проверкой HTTPS для `one.one.one.one`, без системного DNS, HTTP-прокси и перенаправлений. Для переноса нужен рабочий прямой UDP. Сохранение страны донора зависит от Cloudflare и проверяется по фактическому `loc`.

## Подключение к панели FSR

Соберите файл для процессора роутера по таблице ниже. Скопируйте его по SSH под именем `warp-cli` в `/opt/sbin/` на Keenetic с Entware или в `/usr/bin/` на OpenWrt. Файл должен принадлежать root и иметь права `0755`. Обычная установка FSR не скачивает и не собирает утилиту.

В разделе **Эксперт → Транспорт и лимиты** нажмите **Проверить выход / миграцию**. Для прямого теста оставьте поле пустым при пустом `WARP_DONOR_SOCKS`. Для проверки миграции укажите адрес UDP SOCKS5 без пароля в формате `IPv4:порт`. Панель использует зарегистрированный профиль управляемого FSR туннеля. Результат относится только к тестовой сессии. По нему нельзя гарантировать страну следующего соединения.

## Сборка для Linux

Из каталога `tools/warp-cli` запустите `make all` или одну из целей. Нужны Go, Make и оболочка sh. Все сборки используют `CGO_ENABLED=0`.

| Команда | Параметры | Файл |
| --- | --- | --- |
| `make arm64` | `GOARCH=arm64` | `dist/warp-cli-linux-arm64` |
| `make armv7` | `GOARCH=arm GOARM=7` | `dist/warp-cli-linux-armv7` |
| `make mipsle` | `GOARCH=mipsle GOMIPS=softfloat` | `dist/warp-cli-linux-mipsle` |
| `make mips` | `GOARCH=mips GOMIPS=softfloat` | `dist/warp-cli-linux-mips` |

Без Make для ARM64

```sh
CGO_ENABLED=0 GOOS=linux GOARCH=arm64 go build -mod=readonly -trimpath -buildvcs=false -ldflags="-s -w" -o dist/warp-cli-linux-arm64 .
```

`make test` запускает тесты и `go vet`. [Отдельный workflow](../../.github/workflows/warp-cli.yml) проверяет код с детектором гонок и собирает все четыре цели. Локальные тесты создают временные ключи, серверы HTTP/3 и HTTP/2, SOCKS5-релей и изолированный HTTPS-ответчик. Они проверяют смену адреса на одном CONNECT-IP, отказ при блокировке прямого пути и переход на TCP при недоступном QUIC. Для проверки с реальной сетью отдельно требуются действующий профиль и донор. Сборка сама по себе не подтверждает работу на конкретном роутере.

Версии зависимостей закреплены в [go.mod](go.mod) и [go.sum](go.sum). Формат профиля и параметры MASQUE следуют [реализации usque](https://github.com/Diniboy1123/usque/blob/671805cc9fd54748ace416710c886d556fb33bd0/api/masque.go). Исходный код [mipstack](https://github.com/MetaCubeX/mipstack/tree/9a80a07eaeb9) используется без изменений по лицензии [MPL-2.0](https://github.com/MetaCubeX/mipstack/blob/9a80a07eaeb9/LICENSE).
