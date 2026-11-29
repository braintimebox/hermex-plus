# REPORT — State Sync Verification

Версия: 4.5.4 · SHA `32fdb8fc` · CI run `46303357209`

## 1. Обязательные сценарии (§8)

| Сценарий | Ожидание | Результат |
|---|---|---|
| 5 завершённых делегаций | Active = 0 | **PASS по коду** — активность не считается по каталогам; счётчик кнопки теперь `status.stoppable` |
| 3 активные делегации | Active = 3 | NOT TESTED (нет прогона) |
| Завершение делегации | счётчик уменьшается | NOT TESTED |
| Удаление старого каталога | статус не меняется | **PASS по коду** (каталог не участвует в счёте) |
| WebSocket disconnect | корректный reconnect | **PASS по коду** (`BotInbox.swift:898-905`) |
| Серия disconnects | нет параллельных loops | **PASS по коду** (`reconnectTask?.cancel()`) |
| App background/foreground | состояние восстанавливается | NOT TESTED |
| Потеря сети | degraded | NOT TESTED |
| Возврат сети | автосинхронизация | NOT TESTED |
| Pending approval + disconnect | approval сохраняется | **PARTIAL** — сервер персистентен, клиент Desktop не проверен |
| Pending approval + reconnect | исходная карточка | **PARTIAL** — сервер отдаёт по `prompt_id`; клиент Desktop не проверен |
| Повторный Retry | нет дублирования | **PARTIAL** — в Hermex Plus resend одного сообщения; карточки не проверены |
| Истёкший approval | корректный expired | NOT TESTED |
| Завершённая операция | повторное подтверждение не требуется | NOT TESTED |
| Длительный тест соединения | нет периодического loop | NOT TESTED |

## 2. Что подтверждено кодом (не запуском)

1. Подпись «Stop everyone» больше не использует `room.members.count` — проверено
   чтением diff и ad-hoc скриптом (6/6 проверок).
2. `stoppableCount` приходит из `BotRoomReader.status.stoppable`, то есть из
   `counts.queued + counts.running` серверного snapshot.
3. Синтаксис `BotRoomView.swift` — 0 узлов `ERROR` (tree-sitter-swift).
4. `pipeline-precheck.py` — все гейты пройдены, версия 4.5.4 / build 202611292050.

## 3. Чего нет

- Ни один сценарий §8 не выполнен на устройстве.
- Компиляция — на момент написания CI в процессе; результат будет добавлен.
- Причина `code=1005` не установлена: лог не содержит `client_id`.
- Клиент Hermes Desktop не проверялся (нет исходников) — отсюда три `PARTIAL`.

## 4. Риск, который надо назвать

Изменение затрагивает две View-структуры и одну передачу параметра. Риск — ошибка
инициализации (memberwise init). Именно поэтому ждём `unit-build`: до зелёной сборки
фикс не считается применённым.

## 5. Откат

Один коммит `32fdb8fc`. Откат: `git revert 32fdb8fc`. Затрагивает только
`BotRoomView.swift`; серверная часть и данные не меняются.
