# Hydra Mesh — безопасный управляющий контур между «головами» Гидры

## Идея
Каждое устройство — **голова** (head): умеет выполнять задачи и публикует heartbeat.
Управление и обмен заданиями идут через **уже зашифрованную сеть Syncthing** (папка `oc-config`,
подпапка `hydra-mesh`), плюс HTTPS API на VPS `hydra`.

Головы:
- `hydra-vps` — выход в интернет (Xray REALITY/XHTTP, AmneziaWG), API, vault, модели, storage;
- `desktop-abnti97` — Windows: OCR/зрение, TTS/STT, управление рабочим столом, админ-очередь, автоматизация;
- `oneplus-13t` — Termux/Android: SSH, обратный туннель 22022, локальные Xray-эшелоны, Syncthing, failover;
- `be3600-router` — сетевой шлюз: AmneziaWG UDP 51820 → hydra, DHCP, 2.4 ГГц AP.

## Безопасность
- **Транспорт:** Syncthing TLS 1.3 между узлами + HTTPS (TLS) API на `hydra:18555` (self-signed cert в `/etc/hydra-mesh`).
- **Авторизация API:** Bearer-токен = HMAC-SHA256(`mesh.key`, `"hydra-api-token"`), 64 hex; токен не хранится в открытом виде.
- **Задания и результаты:** шифруются AES-256-CBC (OpenSSL CLI, PBKDF2) ключом из `mesh.key`; подписываются HMAC-SHA256.
- **Ключи API провайдеров:** импортированы в `vault.enc` (AES-256-CBC) командой `hydra_mesh.py vault-import-opencode`;
  в репозиторий и логи значения не попадают. `mesh.key` и `vault.enc` — только в закрытой папке с правами `600`
  (Windows: профиль пользователя, Syncthing TLS; Linux/Termux: `chmod 600`).
- **Ротация:** заменить `mesh.key` (и раздать через Syncthing/SSH) → все старые job-подписи и API-токен автоматически недействительны.
- **API на порту 18555** работает только с валидным токеном; при смене ключа требуется перезапуск `hydra-mesh-api.service`.

## Команды (на любом узле, где есть `hydra_mesh.py`)
```bash
python3 hydra_mesh.py init                  # создать папку/ключ/реестр
python3 hydra_mesh.py nodes                 # статус голов + heartbeat
python3 hydra_mesh.py token                 # API-токен (не печатать посторонним)
python3 hydra_mesh.py models                # реестр нейросетевых голов (free-first)
python3 hydra_mesh.py send desktop-abnti97 ping --wait 60
python3 hydra_mesh.py send desktop-abnti97 ocr --cmd "New" --wait 60
python3 hydra_mesh.py send desktop-abnti97 say --cmd "Контур активен" --wait 60
python3 hydra_mesh.py send hydra-vps exec --cmd "hostname; df -h /" --wait 60
python3 hydra_mesh.py send oneplus-13t exec --cmd "uname -a" --wait 60
python3 hydra_mesh.py vault-list            # только имена ключей
```
На телефоне вызов агента идёт внутри proot (чтобы писать в синхронизируемую папку):
```bash
proot-distro login ubuntu -- python3 /data/data/com.termux/files/home/bin/hydra_mesh.py \
  --root /root/.config/opencode/hydra-mesh agent --once --head oneplus-13t
```

## Публичный статус и многопоточный self-test
- `https://192.177.26.105:18555/` — HTML-дашборд «кто в сети» (без секретов, автообновление 30 с);
  `/status.json`, `/healthz` — публичные; `/v1/status`, `/v1/nodes`, `/v1/send` — требуют Bearer-токен.
- `python hydra_swarm.py scenarios` — параллельная проверка всех сценариев (API, hydra, desktop, phone,
  туннель, модели, vault) за ~8 секунд, отчёт в `hydra-mesh/test-report.json` (см. `mesh/SWARM.md`).

## HTTPS API (hydra:18555)
Публично доступны только минимальные `/healthz`, `/status.json` (число активных голов) и `/` (ONLINE/OFFLINE, без имён и ролей).
Детальные `/v1/*` требуют Bearer-токен. Сертификат API лежит в `hydra-mesh/api.crt` (SAN IP 192.177.26.105, TLS ≥1.2) — клиенты проверяют его:
```bash
curl --cacert ~/.config/opencode/hydra-mesh/api.crt -H "Authorization: Bearer <токен>" https://192.177.26.105:18555/v1/status
curl --cacert ~/.config/opencode/hydra-mesh/api.crt -H "Authorization: Bearer <токен>" https://192.177.26.105:18555/v1/nodes
curl --cacert ~/.config/opencode/hydra-mesh/api.crt -X POST -H "Authorization: Bearer <токен>" -H "Content-Type: application/json" \
  -d '{"target":"desktop-abnti97","action":"ping","wait":60}' https://192.177.26.105:18555/v1/send
```
Telegram/браузер покажет предупреждение самоподписанного сертификата — для API-клиентов используется `api.crt`; `hydra_swarm.py` проверяет сертификат автоматически.
Для `hydra-vps` API выполняет действие сразу; для остальных голов задание кладётся в `inbox` и результат
возвращается через `outbox` после синхронизации (обычно 10–60 с). Если голова офлайн — задание остаётся в inbox
и выполнится при её возвращении (автономная доставка).

## Агенты (самовосстановление)
- Windows: задача `\Hydra\MeshAgent` (pythonw, скрыто, каждую минуту) + `\Hydra\DesktopGuard`.
- hydra: `hydra-mesh-agent.timer` (каждые 15 с), `hydra-guard.timer` (каждые 2 мин), `hydra-mesh-api.service` (always).
- Телефон: `hydra-guard-phone.sh` в tmux (каждые 60 с; внутри вызывает mesh-агента).
- Новый узел: `hydra_provision_node.sh --name newhead --ssh root@IP --role fallback`.
- Развитие/обучение: `hydra_evolve.py` (systemd timer на hydra) анализирует heartbeat, логи guard, модели и
  дописывает `knowledge.md` + `evolution-report.json` в mesh-папку; отчёт синхронизируется на все головы.

## Сменные нейросетевые головы
`models.json` перечисляет независимые бесплатные/локальные сети (TokenHarbor free, Gemini, Cerebras, Cloudflare,
Z.AI, Cohere, FCM-роутер, Ollama local, g4f, opencode-go только как last-resort).
`model-fallback.json` переключает OpenCode между ними при rate-limit/5xx/timeout; DeepSeek — лишь одна из сменных голов.
Ключи провайдеров лежат в `vault.enc`; новые ключи добавляются `vault-set <provider> <key>` и сразу доступны всем головам
через синхронизацию (без записи в git и без вывода в лог).
