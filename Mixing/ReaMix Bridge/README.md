# ReaMix Bridge

Lua-мост внутри REAPER для внешнего управления проектом через файловую JSON-очередь. Используется Python-клиентом `reamix` — репозиторий [karamush/ReaMixingBridge](https://github.com/karamush/ReaMixingBridge) (клиент, хелперы для сведения/мастеринга, анализ аудио и документация), но протокол открыт — команды можно слать любым языком.

## Файлы

- `Karamush Mix Bridge.lua` — точка входа: `defer`-цикл, очередь, heartbeat, undo-обёртка, ротация лога.
- `Show ReaMix IPC Path.lua` — вспомогательный экшен: печатает в консоль REAPER путь к `ipc/` и готовый сниппет для Python.
- `lua/json.lua` — минимальный JSON encoder/decoder без зависимостей.
- `lua/handlers.lua` — реализация команд (tracks, FX, params, sends, items, envelopes, render, actions).
- `ReaMix Bridge.lua` — метапакет ReaPack (не запускается как действие).

## Установка

**ReaPack:** импортировать репозиторий `https://github.com/karamush/REAPER-ReaScripts/raw/main/index.xml`, установить пакет **ReaMix Bridge** (категория `Mixing/ReaMix Bridge`). Появится действие `Karamush Mix Bridge.lua`.

**Вручную:** скопировать папку `ReaMix Bridge` целиком (вместе с подпапкой `lua`) в `Scripts` REAPER, затем `Actions → Show action list → New action → Load ReaScript... → Karamush Mix Bridge.lua`. Если скопировать только основной `.lua`, он не найдёт `lua/json.lua` и `lua/handlers.lua`.

## Запуск и остановка

- Запустить действие `Karamush Mix Bridge.lua`. Оно работает в фоне; повторный запуск безопасен (второй экземпляр завершится, увидев свежий heartbeat).
- При старте рядом со скриптом создаётся `ipc/`:
  - `queue/` — входящие команды;
  - `responses/` — ответы;
  - `tmp/` — временные файлы;
  - `logs/bridge.log` — лог (ротация при 2 МБ);
  - `bridge.alive` — heartbeat (эпоха, обновляется ~раз в секунду).
- Остановить мост можно командой `shutdown` (или закрыть REAPER).
- Чтобы узнать путь к `ipc/` для Python-клиента, запустите действие `Show ReaMix IPC Path.lua` — оно выведет в консоль REAPER путь к папке `ipc/`, корень моста, команду `reamix config set-ipc "<путь>"`, готовую строку `Bridge(ipc_dir=...)` и вариант с переменной окружения `REAMIX_ROOT`.

## Протокол

Команда — JSON-объект в `ipc/queue/<id>.json` (пишется атомарно через `ipc/tmp`):

```json
{"id": "20261230T101500-123456789-1234-0001-abcdef", "cmd": "fx.params", "args": {"track": 4, "fx": 0}}
```

Ответ — `ipc/responses/<id>.json`:

```json
{"id": "20261230T101500-123456789-1234-0001-abcdef", "ok": true, "result": [...]}
```

Ошибка: `{"id": "...", "ok": false, "error": "текст + traceback"}`. Файлы ответов/ошибок клиент забирает сам; мост пишет ответ атомарно. Команды, меняющие проект, выполняются в undo-блоке `ReaMix: ...`.

Селекторы дорожек: номер **с 1**, GUID (`{...}` или без скобок), `"master"`. Индексы FX, параметров, айтемов, sends и конвертов — **с 0**, как в REAPER API. `fx` и `param` также принимают точное имя.

## Команды

| Группа | Команды |
|---|---|
| Сервис | `ping`, `shutdown` |
| Проект | `project.info`, `project.markers`, `project.save_as`, `project.save_copy` |
| Транспорт | `transport.get`, `transport.set` |
| Дорожки | `tracks.list`, `track.get`, `tracks.set`, `tracks.add` |
| Плагины | `fx.list`, `fx.params`, `fx.param.set`, `fx.set_params`, `fx.add`, `fx.remove`, `fx.set_enabled`, `fx.set_offline`, `fx.set_preset`, `fx.move` |
| Sends | `sends.list`, `sends.add`, `sends.set`, `sends.remove` |
| Айтемы | `items.list`, `items.add`, `items.set` |
| Конверты | `env.list`, `env.get`, `env.create_fx`, `env.add_points`, `env.clear`, `env.set_active` |
| Рендер/действия | `render.get_settings`, `render.configure`, `render.start`, `action.run` |

Примеры:

```json
{"id": "1", "cmd": "tracks.list", "args": {}}
{"id": "2", "cmd": "tracks.set", "args": {"track": 4, "vol_db": -1.0, "pan": 0.0}}
{"id": "3", "cmd": "fx.param.set", "args": {"track": 4, "fx": 1, "param": 3, "normalized": 0.6}}
{"id": "4", "cmd": "sends.add", "args": {"track": 4, "dest": 15, "vol_db": -8.0, "mode": 0}}
{"id": "5", "cmd": "render.configure", "args": {"bounds": "project", "format": "evaw", "directory": "renders", "pattern": "mix"}}
```

Полный список аргументов и результатов — в `docs/COMMANDS.md` репозитория [ReaMixingBridge](https://github.com/karamush/ReaMixingBridge) (Python-пакет `reamix`).

## Заметки

- Мост не читает `RENDER_STATS` / `RENDER_STATS_SUMMARY`: в REAPER 7.83 это вызывает модальный запрос и обрывает скрипт.
- В `render.configure` используйте ASCII-шаблоны имён: кириллица в `RENDER_PATTERN` превращается в `?`/`_`.
- Перед рендером в существующий файл лучше удалить старый файл (иначе REAPER может показать модальный запрос на перезапись, и вызов зависнет).
- Если offline-рендер внезапно выдаёт тишину, помогает перезапуск действия моста / переключение master FX (см. `docs/WORKFLOW.md` в ReaMixingBridge).
- Python-клиент по умолчанию ищет `ipc/` в корне ReaMixingBridge; для моста, установленного через ReaPack, укажите `REAMIX_ROOT` / `ipc_dir` на папку установленного пакета.
