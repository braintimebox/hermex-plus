# 05 — Fixes and Regression Tests

| # | Файл | Изменение | Обоснование | Regression test |
|---|---|---|---|---|
| 1 | `SessionListMutationTests.swift` | 30 default-ветвей отвечают на `/api/profiles` телом `{"ok": true}` | `SessionListViewModel.swift:487` вызывает `profiles()`; декодер толерантен к отсутствию поля | сами тесты: если `load()` перестанет звать profiles — ветка не сработает |
| 2 | `FilePathSearchTests.swift` | `/api/list` → `/api/files` | `Endpoints.swift:278-281`, сервер `files.py:743` | те же listing-тесты |
| 3 | `APIClientWorkspaceFileTests.swift` | 2 места | там же | два теста directory list |
| 4 | `APIEndpointContractTests.swift` | 2 строки таблицы | там же | контракт endpoint |
| 5 | `ChatViewModelSendTests.swift` | 1 место | там же | тест восстановленного draft-референса |
| 6 | `FileBrowserViewModelTests.swift` | 1 место | там же | листинг в file browser |
| 7 | `.github/workflows/build-ipa.yml` | `publish.needs` + шаг отказа | 159 падений не мешали релизу | `scripts/check-workflow-gates.py` |
| 8 | `scripts/check-workflow-gates.py` | новый | защита от отката gate | сам скрипт + негативные прогоны |

## Чего в списке нет

Нет ни одного изменения production-кода ради тестов. Все правки — в тестах и CI, кроме
`BotRoomView.swift` из 4.5.4 (счётчик Stop everyone), который к этим падениям отношения не имеет.

## Проверка Stop everyone (Этап E)

| Требование | Статус |
|---|---|
| только `queued + running` | PASS (`BotGroupRoom.swift:124`) |
| число участников не влияет | PASS (подпись больше не читает `members.count`) |
| при 0 действие недоступно | PASS (`mayStop` → `stoppable == 0` → «Nothing is running») |
| при >0 доступно | PASS |
| завершённые/отменённые не считаются | PASS — сервер отдаёт только queued/running |
| UI не показывает ложное число | PASS |

**Отдельный regression test не добавлен:** существующих тестов BotRoom для счётчика нет,
а писать новый UI-тест без возможности запустить его локально — значит добавить непроверенный
тест. Зафиксировано как незакрытый пункт.
