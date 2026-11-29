# FIX — WebSocket Recovery

## 1. Что уже есть в Hermex Plus (VERIFIED, не менялось)

| Требование §4.2 | Состояние | Место |
|---|---|---|
| Exponential backoff | есть, массив задержек | `BotInbox.swift:898` |
| Ограничение параллельных попыток | есть, `reconnectTask?.cancel()` | `:900` |
| Отмена устаревших задач | есть, тот же cancel + `Task.isCancelled` | `:901-903` |
| Heartbeat / dead connection | частично: `lastHostActivityAt`, `turnStalled` | `BotConversation.swift:991-992` |
| Восстановление состояния после подключения | есть: snapshot через `authority.attach` | `session_hosted_rpc.py:253` |
| Jitter | **нет** | — |

Вывод: reconnect-loop, который виден на скриншоте, **не из Hermex Plus**. Наш клиент
держит один активный reconnect и отменяет предыдущий.

## 2. Серверная сторона (VERIFIED)

`tui_gateway.ws` пишет закрытия с `reason=client_disconnect(code=…)`:
```
19:24:34 code=1000 messages=24
19:24:36 code=1000 messages=2
19:24:51 code=1005 messages=23
19:24:52 code=1005 messages=37
```
`code=1005` — «close frame без статуса». Это не доказательство намеренного обрыва:
так закрывается соединение при обрыве транспорта, засыпании сети или завершении
процесса. По §4.1 ТЗ эту причину нельзя объявлять установленной.

Что видно по времени: пары закрытий с интервалом 1–2 секунды и новыми peer-портами —
это два клиента (или два reconnect-цикла) подключаются подряд. Со стороны сервера
нельзя отличить «клиент переподключается» от «клиент держит два соединения».

## 3. Что можно доказать и что нельзя

| Утверждение | Статус |
|---|---|
| Hermex Plus не создаёт параллельных reconnect | VERIFIED (код) |
| Сервер закрывает соединения по инициативе клиента | VERIFIED (reason=client_disconnect) |
| Причина 1005 — конкретный дефект клиента Hermes Desktop | **NOT VERIFIED** (код клиента недоступен) |
| Один и тот же клиент создаёт пары соединений | **NOT VERIFIED** (нет client_id в логе) |

## 4. Изменение клиента (единственное в этой задаче)

Счётчик кнопки Stop:
```
— let count = room.members.count
+ stoppableCount > 0 ? "Stop everyone (\(stoppableCount))" : "Stop everyone"
```
и прокидка `stoppableCount: reader.status.stoppable` через
`BotRoomRowView` → `BotRoomEventView`.

## 5. Что нужно, чтобы закрыть §4.1

Добавить в серверный лог `connection_id`, `client_id` (если клиент его присылает),
`session_id`, `profile`, `reconnect_attempt`. Сейчас лог даёт только peer-порт и код
закрытия — этого недостаточно, чтобы отличить два клиента от одного цикла.

Без этого дальнейшие выводы о 1005 были бы догадкой. Предлагаю отдельную задачу:
«добавить корреляцию WS-соединений» — она мала и обратима.
