# AUDIT — State Sync Root Cause

Дата: 29.11.2026 · База: Hermex Plus 4.5.3 → 4.5.4 · Hermes `v0.23.2+994.g5d88f6e`
Режим: investigation, код менялся только после подтверждения причины.

## 0. Поправка к предыдущему диагнозу

Вчера я предположил, что «Stop everyone (5)» — это пять завершённых делегаций из
`delegation/live`. **Это неверно, и я это отзываю.** Проверка исходника показала:

`BotRoomView.swift:735` → `let count = room.members.count`

Счётчик — количество участников комнаты. Делегации к кнопке отношения не имеют.
Правило «после ложной гипотезы — переаудит» применено: ниже всё заново, по коду.

## 1. Три симптома — три разных причины

| Симптом | Причина | Класс |
|---|---|---|
| «Stop everyone (5)» при простое | подпись = `room.members.count`, а не число остановимых задач | **наша ошибка UI** |
| «administration is working…» бесконечно | `turn = .needsAttention`, потому что сервер отдаёт `pending_approval` | поведение корректное, причина в approval |
| «Connection lost», WS 1000/1005 каждые 15–60 с | обрывы на стороне клиента Hermes Desktop | **чужой код**, диагностика ограничена |

## 2. Delegation lifecycle — не источник проблемы (VERIFIED)

Проверено:

- `tools/delegation_live_log.py:25` — `LIVE_RETENTION_DAYS = 7`.
- `:251` — `prune_stale_live_dirs(root=...)` вызывается при создании новой делегации.
- Все 5 каталогов имеют заполненный `completed` и задачи в статусе `completed`
  (24–27.11). Возраст 2–5 дней < 7 → лежат законно.

**Активность делегации никогда не определялась по каталогу.** Серверный счётчик —
`gateway/readiness.py:84` `active_delegations`, источник `hermes_cli.goals.count_active_delegations`
(`gateway/run_goals.py:329-341`), состояния `running/stalling/finalizing`
(`tools/async_delegation.py:105`). Каталог транскриптов в это не входит.

Итог: §3.1 и §3.3 ТЗ описывают механизм, который уже разделён правильно.

## 3. Откуда берётся «(5)» и что должно быть (VERIFIED)

```
BotGroupRoom.swift:110  let stoppable: Int
BotGroupRoom.swift:124  stoppable = counts.queued + counts.running   ← серверный snapshot
BotRoomReader.swift:249 if status.stoppable == 0 → "Nothing is running in this room."
```

То есть в системе уже было правильное число (`status.stoppable`), по которому
проверяется `mayStop`, — но подпись кнопки его не использовала.

**Исправление (4.5.4):** `stoppableCount` прокинут
`BotRoomView → BotRoomRowView → BotRoomEventView`; подпись берёт его; при нуле
число не печатается.

## 4. Approvals: серверная часть персистентна (VERIFIED)

```
gateway/session_hosted_rpc.py:253  snapshot = await self.authority.attach(...)
:254-259  если есть prompt kind == 'approval' → status='waiting_for_approval',
          pending_approval = {...prompt, 'request_id': prompt['prompt_id']}
:301-310  _approve: ищет prompt по prompt_id и вызывает authority.respond(...)
```

Подтверждение **не привязано к WebSocket**: оно живёт в authority сессии, адресуется
`prompt_id`, ответ идёт через `authority.respond`. Значит после reconnect сервер
способен отдать тот же `pending_approval` — и отдаёт, потому что `_info` каждый раз
заново вызывает `attach`.

Сообщение «Answer the request in Hermes Desktop on this same connection» — **не
серверное** (`grep` по `~/.hermes` не находит строку). Это логика клиента Hermes
Desktop. Код клиента недоступен → **частично проверено**, механику привязки
утверждать не могу.

## 5. Client state machine в Hermex Plus — корректна (VERIFIED)

```
BotConversation.swift:957  attention = pendingRequest != nil || !serverRequests.isEmpty
                              || snapshot["pending_approval"] != .null
                              || snapshot["pending_connection"] != .null
:973  if attention { turn = .needsAttention }
:377  mayStop = connected && turn ∈ {running, submitting, needsAttention}
```

Клиент не выдумывает активность: `needsAttention` появляется только при серверном
`pending_approval`. Если пользователь видит «working» — значит сервер реально отдаёт
ожидающее подтверждение.

## 6. WebSocket reconnect — в Hermex Plus механизм есть (VERIFIED)

```
BotInbox.swift:898  let delay = reconnectDelays[min(reconnectAttempts, ...)]
:899  reconnectAttempts += 1
:900  reconnectTask?.cancel()        ← отмена предыдущей попытки
:901  reconnectTask = Task { sleep(delay); await self.open() }
```

Exponential backoff, отмена устаревшей попытки, единственный Task. Параллельных
reconnect loops в нашем клиенте нет.

Серверные обрывы (`ws closed ... code=1000/1005`) идут от другого клиента —
Hermes Desktop. По §4.1 ТЗ 1005 не доказывает намеренный обрыв: это «close frame без
статуса», типично при обрыве транспорта или завершении процесса. Точная причина —
**NOT VERIFIED**, нужен лог клиента.

## 7. Итог по трём проблемам ТЗ

| Пункт ТЗ | Фактическое состояние |
|---|---|
| 1.1 ложное количество активных делегаций | **опровергнуто**: счётчик был из members комнаты; делегации ни при чём |
| 1.2 reset loop | в нашем клиенте механизма нет; обрывы — Hermes Desktop, причина NOT VERIFIED |
| 1.3 потеря approvals | серверная часть персистентна; клиентская привязка — чужой код, NOT VERIFIED |
