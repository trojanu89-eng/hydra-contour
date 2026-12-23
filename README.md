# Hydra Contour — личный замкнутый сетевой контур

Единый выход для Windows, Linux и Termux/Android через один VPS `192.177.26.105` (США, EWR):
вход и выход — один и тот же IP. Секреты (UUID, publicKey, shortId, path) в репозитории **не хранятся**.

## Что уже работает на Desktop

- Приложение **HydraContour** (`client/HydraContour.cs`):
  - автозапуск с Windows (`HKCU\...\Run`: `HydraContour.exe --auto --minimized`);
  - само поднимает Xray, проверяет канал и включает системный прокси Windows `127.0.0.1:20809`;
  - при 2-х неудачных проверках подряд **само откатывает** системный прокси и останавливает Xray — интернет не остаётся «в никуда»;
  - локальные прокси: HTTP `127.0.0.1:20809`, SOCKS5 `127.0.0.1:20808`, локальные и частные сети идут мимо прокси;
  - обходит чужой TUN (Incy) через привязку исходящего сокета Xray к физическому интерфейсу (`sockopt.interface`).
- Транспорт (авто-режим): основной путь — локальный прокси Xray (`freedom`) через `gatewayInterface: Ethernet 2`
  → BE3600 → AmneziaWG UDP `51820` → hydra → интернет; выход всегда `192.177.26.105` (US).
  Если шлюз недоступен — резервный путь VLESS+REALITY XHTTP `8443` (SNI `www.vk.ru`) через физический Wi-Fi;
  дополнительные входы на VPS: `443` (TCP REALITY `dl.google.com`), `33236` (TCP REALITY `www.vk.ru`), `2096/28322/9443`, `51820/udp`.
- Админ-помощник Windows (`admin/`): задача `\Hydra\AdminWorker` (Highest, at logon) + очередь `C:\ProgramData\HydraContour\admin\queue`;
  обёртка `hydra-admin` выполняет команды с правами администратора без повторного UAC.
- `HydraDesktop.exe` (`desktop/HydraDesktop.cs`): скриншот, список/фокус окон, клик, ввод текста, клавиши, буфер обмена.

## Установка

### Windows (PowerShell)

```powershell
git clone https://github.com/trojanu89-eng/hydra-contour.git
cd hydra-contour
powershell -ExecutionPolicy Bypass -File .\install.ps1 -ConfigPath C:\path\client.json
```

Либо параметрами: `-Uuid ... -PublicKey ... -ShortId ... -ServerName www.vk.ru -Port 8443 -Network xhttp -Path /...`.
Скрипт скачивает закреплённый Xray-core v26.3.27, определяет физический интерфейс, пишет конфиг и проверяет канал.
Системный прокси включается только при `-SystemProxy` и только после успешной проверки.

### Linux / Termux

```bash
curl -fsSL https://raw.githubusercontent.com/trojanu89-eng/hydra-contour/main/install.sh | bash -s -- \
  --uuid <UUID> --pubkey <PUBKEY> --shortid <SID> --sni www.vk.ru --port 8443 --network xhttp --path /<PATH>
```

## Админ-помощник (один раз подтвердить UAC)

```powershell
powershell -ExecutionPolicy Bypass -File .\admin\install-hydra-admin.ps1
```

После установки:

```powershell
& "$env:USERPROFILE\.local\bin\hydra-admin.ps1" -Command "whoami /groups | Select-String 'S-1-16-12288'"
& "$env:USERPROFILE\.local\bin\hydra-admin.ps1" -File .\some-elevated-script.ps1
```

## Проверка

```powershell
curl.exe -x http://127.0.0.1:20809 https://1.1.1.1/cdn-cgi/trace   # ip=192.177.26.105, loc=US
```

## Безопасность

- Не коммитьте `client.json`, UUID, privateKey, shortId и path в публичный репозиторий.
- Системный прокси не включается, если канал не прошёл проверку; при сбое откатывается автоматически.
- Incy/TUN и текущая маршрутизация не изменяются; BE3600 и существующий туннель AWG не затрагиваются.
- Часовой пояс на REALITY не влияет, но системное время должно быть синхронизировано (NTP); на Desktop время синхронизируется через админ-помощник.

## Инструменты для агента (без подписок и лишних токенов)

- `tools/hydra-see.ps1` (или `hydra-see.cmd`) — **зрение без картинок**: снимок экрана → встроенный Windows OCR (ru/en)
  → строки с координатами; `-Find "текст"` ищет элемент, `-Find "текст" -Click` находит и кликает.
  Экономит токены: модель читает текст, а не изображение.
- `tools/hydra-say.ps1` — озвучка через Windows SAPI (голоса ru-RU/en-US), `tools/hydra-hear.ps1` — распознавание речи с микрофона.
- `tools/HydraDesktop.cs` — `hydra-desktop.exe`: скриншот, окна, фокус/сворачивание, клик, ввод текста, клавиши, буфер обмена.
- `tools/hydra-admin.ps1` — выполнение команд с правами администратора через очередь `\Hydra\AdminWorker` (без повторного UAC).
- `guard/` — **HydraGuard**: самовосстановление интернета и защищённой сети на Windows, VPS и Termux (см. `guard/README.md`).
- `mesh/` — **Hydra Mesh**: зашифрованная управляющая сеть между головами (VPS, Desktop, OnePlus, BE3600), HTTPS API с Bearer-токеном, AES+HMAC задания, vault для API-ключей, реестр сменных нейросетевых голов, провижининг новых серверов и скрипт развития (см. `mesh/README.md`, `mesh/SWARM.md`).
- `multi-agent/HERMES-ROUTER.md` — распределение задач по субагентам (explore/analyst/coder/tester/security) и бесплатным/дешёвым моделям.

## Документация

- `docs/ARCHITECTURE.md` — схема контура, порты, отказоустойчивость.
- `multi-agent/HERMES-ROUTER.md` — маршрутизация задач между субагентами и экономия токенов.
