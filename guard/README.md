# HydraGuard — самовосстанавливающийся контур (Desktop / VPS / Termux)

Система обнаружения и устранения неполадок доступа в интернет и защищённой сети.
Работает только с шифрованными каналами (VLESS+REALITY/XHTTP, AmneziaWG, SSH, Tailscale, локальные Xray-прокси);
не оставляет открытых/незащищённых маршрутов и не отключает активный Android VPN (Incy).

## Узлы

### 1. Windows Desktop — `desktop-guard.ps1`
Задача `\Hydra\DesktopGuard`, каждые 2 минуты + при входе, скрыто (`-WindowStyle Hidden`).
Проверяет и лечит:
- `HydraContour.exe` (запуск `--auto --minimized`, если упал);
- Syncthing (запуск скрыто, если не работает);
- `\Hydra\AdminWorker` (запуск, если остановлен);
- здоровье контура через `127.0.0.1:20809`: внешний IP обязан быть `192.177.26.105`;
- **аварийный откат**: если системный прокси указывает на `127.0.0.1:20809`, а контур не отвечает — прокси немедленно выключается (WinINET refresh), чтобы не оставить ПК без интернета;
- прямой доступ в интернет и доступность шлюза BE3600 `192.168.2.1`;
- расхождение часов > 60 с → очередь админ-задачи `w32tm /resync /force` (не чаще 30 мин).
Лог: `%LOCALAPPDATA%\hydra-contour\logs\desktop-guard.log`.

### 2. VPS hydra — `hydra-guard.sh`
systemd timer `hydra-guard.timer` каждые 2 минуты (`/opt/hydra-guard/hydra-guard.sh`).
Проверяет и перезапускает только упавшие сервисы:
- `xray.service`, `xray-extra.service`, `xray-grp.service` + входные порты `443`, `33236`, `8443`;
- `amneziawg-go@awg0.service` и интерфейс `awg0`;
- `tailscaled.service`, `ssh.service`;
- Syncthing (systemd unit или живой процесс);
- исходящий интернет и IP выхода `192.177.26.105`;
- при заполнении диска ≥97% автоматически чистит journal до 200 МБ и apt-кэш.
Лог: `/var/log/hydra-guard.log`.

### 3. OnePlus Termux — `hydra-guard-phone.sh`
Запускается в tmux-сессии `hydra-guard` (каждые 60 с) и из Termux:Boot (`30-hydra-guard.sh`).
Проверяет и лечит:
- `sshd` Termux (порт 8022) — перезапуск при падении;
- обратный SSH-туннель на hydra (`22022` → телефон 8022) через `~/bin/tunnel-start`;
- локальный шифрованный Xray-прокси `127.0.0.1:11091` и Syncthing в proot Ubuntu (через существующие `vpn-ensure.sh`, `syncthing-ensure.sh`, эшелоны proxy);
- демон Tailscale (userspace) через `~/bin/tailscale-ensure`;
- общий доступ телефона в интернет;
- не трогает активный VPN-сервис Incy (`com.cogwheel.vpn`) и системные настройки Android.
Лог: `~/hydra-guard.log`.

## Установка
```powershell
# Windows (через админ-очередь, без повторного UAC)
powershell -ExecutionPolicy Bypass -File .\guard\install-desktop-guard.ps1
```
```bash
# VPS
scp guard/hydra-guard.sh hydra:/opt/hydra-guard/hydra-guard.sh
ssh hydra "chmod +x /opt/hydra-guard/hydra-guard.sh && systemctl enable --now hydra-guard.timer"
```
```bash
# Termux
cp guard/hydra-guard-phone.sh ~/bin/ && chmod +x ~/bin/hydra-guard-phone.sh
cp guard/30-hydra-guard.sh ~/.termux/boot/ && chmod +x ~/.termux/boot/30-hydra-guard.sh
tmux new-session -d -s hydra-guard "while true; do bash ~/bin/hydra-guard-phone.sh; sleep 60; done"
```

## Принцип «не сломать»
- Перезапуск сервиса выполняется только при подтверждённом отказе.
- Системный прокси на Desktop включается только после проверки IP; при сбое — откат.
- На телефоне не переключается VPN и не меняются маршруты; используются существующие шифрованные туннели.
- Все проверки идут по уже зашифрованным каналам (REALITY/XHTTP/AWG/SSH) либо по localhost.
