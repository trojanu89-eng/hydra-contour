# Архитектура Hydra Contour

```
Desktop Windows (HydraContour.exe)
  ├─ Основной путь: Xray local proxy 127.0.0.1:20808/20809
  │    └─ freedom outbound, sockopt.interface = Ethernet 2
  │         └─ BE3600 (192.168.2.1) → AmneziaWG UDP 51820 → hydra (10.66.66.1/192.177.26.105) → интернет
  │              exit IP 192.177.26.105 (US)
  └─ Резерв: VLESS+REALITY XHTTP 192.177.26.105:8443 (SNI www.vk.ru) через Wi-Fi
       └─ Xray server (hydra) ──► интернет, exit IP 192.177.26.105 (US)

Резерв с домашнего провайдера:
  - TCP 33236 REALITY vision (SNI www.vk.ru) — owner-tcp-vk
  - TCP 443 REALITY (SNI dl.google.com) — основной, но с части провайдеров режется
  - TCP 8443 XHTTP REALITY (SNI www.vk.ru)
  - UDP 51820 AmneziaWG — BE3600 и телефон, выход также 192.177.26.105
```

## Почему был сбой и как исправлен

1. Incy поднимает TUN и маршруты `0.0.0.0/1`, `128.0.0.0/1` с метрикой 0, перехватывая весь трафик.
   Прямой выход Xray через этот TUN приводил к `REALITY: received real certificate`.
2. Решение: `streamSettings.sockopt.interface = "Беспроводная сеть 4"` (или иной физический адаптер).
   Xray открывает TCP через физический интерфейс в обход TUN. Системные маршруты и Incy не меняются.
3. С домашнего IP порт 443 до VPS периодически режется провайдером/DPI; порт 8443 (XHTTP) стабильно отвечает.
   Приложение автоматически проверяет канал и использует рабочий вход.

## Автоматизация Desktop

- `HKCU\Software\Microsoft\Windows\CurrentVersion\Run\HydraContour` = `HydraContour.exe --auto --minimized`.
- При старте: определить физический интерфейс → поднять Xray → проверить `https://1.1.1.1/cdn-cgi/trace` через локальный прокси → только после успеха включить системный прокси.
- Каждые 10 с health-check; 2 сбоя подряд → отключить системный прокси (вернуть исходные значения реестра) и остановить Xray; повтор через 60 с.
- Исходные настройки WinINET сохраняются и восстанавливаются; при аварийном завершении при следующем старте «зависший» прокси на 20809 откатывается.

## Админ-помощник

- Задача `\Hydra\AdminWorker` (текущий пользователь, `RunLevel=Highest`, триггер AtLogOn) запускает `worker.ps1` из `C:\ProgramData\HydraContour\admin`.
- Очередь `queue\*.ps1`, результаты `results\*.out/.exit`, лог `logs\worker.log`; ACL только SYSTEM, Administrators и пользователь.
- Обёртка `hydra-admin.ps1` пишет задание и ждёт результат; повторный UAC не требуется.
- Установка требует одного подтверждения UAC (создание задачи Highest невозможно из среднего уровня целостности).

## Часовые пояса и время

- Сервер `hydra`: Europe/Moscow, NTP активен, UTC-время совпадает с HTTP Date.
- Desktop: временная зона Russian Standard Time (+03:00); расхождение часов с интернетом устраняется через `w32tm /resync` от админ-помощника.
- REALITY не зависит от часового пояса, но точность часов желательна для стабильности TLS.
