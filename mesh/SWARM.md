# Hydra Swarm — многопоточная проверка и ускорение задач

`mesh/hydra_swarm.py` — многопоточный оркестратор без LLM-вызовов (не сжигает токены):
запускает проверки и задания параллельно через `ThreadPoolExecutor`, HTTPS API Hydra Mesh
и SSH, объединяет результаты, пишет отчёт `hydra-mesh/test-report.json` (синхронизируется на все головы).

## Команды
```bash
python hydra_swarm.py scenarios        # полный self-test, exit code 0 если всё критичное PASS
python hydra_swarm.py scenarios --json # то же в JSON (для агентов/автоматики)
python hydra_swarm.py probe            # быстрый параллельный health-probe
python hydra_swarm.py dispatch --targets all --action status --timeout 60
python hydra_swarm.py dispatch --targets desktop-abnti97,oneplus-13t --action exec --cmd "hostname" --timeout 60
```
В `scenarios` параллельно проверяются 9 сценариев:
`api_healthz`, `api_auth` (401 без токена / 200 с токеном), `api_nodes` (heartbeats hydra/desktop/oneplus),
`desktop_contour` (системный прокси → IP 192.177.26.105, процессы, задачи `AdminWorker/DesktopGuard/MeshAgent`),
`hydra_services` (xray/xray-extra/xray-grp/amneziawg/tailscale/ssh/mesh-api/timers, awg0, диск, egress IP),
`phone_termux` (SSH, guard tmux, Syncthing, локальный Xray-прокси, интернет),
`phone_reverse_tunnel` (порт 22022 на hydra), `models_free_first` (пул бесплатных моделей без платных),
`vault_encrypted` (vault.enc + mesh.key).

## Публичный статус «я в сети» с любого устройства
- `https://192.177.26.105:18555/` — HTML-страница статуса (обновляется каждые 30 с, без секретов):
  какая голова онлайн/офлайн и возраст heartbeat.
- `https://192.177.26.105:18555/status.json` — то же в JSON.
- `https://192.177.26.105:18555/healthz` — минимальная проверка доступности API.
- Детальный статус/управление — только с Bearer-токеном (`python hydra_mesh.py token`).

## Мультиагентная работа и экономия токенов
- Тяжёлые проверки, сбор логов, аудит идут через субагентов (`explore`, `analyst`, `devops`, `tester`, `security`)
  и `hydra_swarm.py` (детерминированные многопоточные проверки вообще не требуют токенов LLM).
- В основную сессию возвращаются только PASS/FAIL/краткий отчёт + пути к файлам.
- Модели: DeepSeek — сменная голова; `model-fallback.json` содержит только бесплатные/локальные провайдеры
  (TokenHarbor free, Gemini, Cerebras, Cloudflare, Z.AI, FCM, Ollama local); платный `opencode-go` удалён из цепочки.
- Ключи провайдеров — в `vault.enc` (AES-256), не в git и не в логах.
