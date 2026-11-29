# HermeX Plus 4.5.3 — Audit of the Existing Telemetry (§2)

База: `89923e6b`, версия 4.5.2. Режим: read-only чтение кода.
Метод: каждый компонент прочитан в исходнике; ниже — что он **фактически** делает,
а не что обещает имя. Все утверждения проверяемы по указанным файлам.

---

## 1. Сводная таблица

| Компонент | Файл | Что измеряет фактически | Где собирает | Пробел | Действие в 4.5.3 |
|---|---|---|---|---|---|
| `HermexLogger` | `HermexLogger.swift` | Событие → envelope v2 (`schemaVersion`, `eventId`, `monoMs`, `sessionId`, `background`), batching, retry, ring buffer 100 | `queue.async` (private serial) | `UIApplication.applicationState` читался **из фоновой очереди** на каждом событии | **Исправлено** (§8.2) |
| `TelemetryEventQueue` | `HermexLoggerQueue.swift` | Durable JSONL: append-only, cap 10 000 событий, дедуп по `key`, приоритетные события, trim | Своя очередь, append на диск | `acknowledge` переписывает файл; стоимость rewrite не измерена | Не менялось (нет доказанной необходимости) |
| `PhaseTelemetry` | `Config/PhaseTelemetry.swift` | per-phase: count, p50, p90, max + `record(milliseconds:)`; flush окнами | Вызывающий поток, `NSLock` | Нет фазы для построения строки транскрипта | **Добавлена** `transcriptRowBuild` |
| `SpanTracer` | `SpanTracer.swift` | `spanId`/`parentSpanId`/`operationId`/`durationMs`/`exclusiveDurationMs`, лимит активных, двойной `end` — no-op | Вызывающий поток | Hitch не привязан к активному span; нет авто-родительства между потоками | Не менялось (§6 частично) |
| `HeavyOperationTracker` | `MainThreadWatchdog.swift` | Какую операцию main выполняет сейчас | Только main thread | **Хранил одну пару** → вложенный `begin` затирал внешнюю метку | **Исправлено** (§8.1) |
| `MainThreadWatchdog` | `MainThreadWatchdog.swift` | Freeze-детект, Mach-снимок стека main, `recentFrameLog`, `frameStats` | Своя очередь + main | Не измеряет длительность MainActor-операций; queue latency недоступна | Не менялось (§7 не выполнен) |
| `FrameTimeMonitor` | `FrameTimeMonitor` (в `MainThreadWatchdog.swift`/`Config`) | Интервалы кадров, гистограмма, корзины `<8.33`/`>16.7` | Display link | Нет атрибуции кадра к операции | Не менялось |
| `HitchMeter` | `Config/HitchMeter.swift` | `hitchMillisecondsPerSecond`, `hitchCount`, герцы за окно 1 с | Display link | Нет связи hitch с операцией или строкой | **Косвенно**: hitch-отчёт теперь получает путь операции через `snapshot()` |
| JSONL storage | `HermexLoggerQueue.swift` | `pending-events.jsonl` в Application Support | Append на диск | Ротации нет — только trim по количеству | Не менялось |
| Webhook | `HermexLogger.swift` | `POST /webhook/hermex-logs` → proxy → `:8912`, batching, серверный дедуп по `clientEventId` | Фоновая очередь | Нет клиентской метрики «сколько событий потеряно при 413/недоступности» | Не менялось |

---

## 2. Дублирование и пересечение ответственности

Это главный риск «второй телеметрии», поэтому фиксирую явно:

1. **`HeavyOperationTracker` и `MainThreadWatchdog`** — разные задачи: первый говорит
   «что выполняется», второй «сколько main был заблокирован». Не дублируют.
2. **`PhaseTelemetry` и `SpanTracer`** — пересекаются по смыслу (оба дают длительность),
   но различаются по назначению: фаза — агрегат по имени без иерархии, span — единичная
   операция с родителем. `Transcript.apply` существует в обоих. Это **осознанное**
   дублирование, а не дефект, но при чтении отчётов их нельзя складывать.
3. **`FrameTimeMonitor` и `HitchMeter`** — оба считают кадры. `FrameTimeMonitor` —
   распределение, `HitchMeter` — секундное окно для HUD. Один источник (display link),
   две агрегации. Дублирования сбора нет.
4. **`HermexLogger` и `TelemetryEventQueue`** — разделение транспорта и хранилища,
   не дублирование.

**Вывод:** нового компонента для задач 4.5.3 не требуется. Все три добавления —
расширения существующих (`PhaseTelemetry` — новая фаза, `MemoryFootprint` — новые
методы, `MainThreadWatchdog` — исправленный трекер).

---

## 3. Пробелы, которые аудит подтвердил

| # | Пробел | Доказательство | Статус |
|---|---|---|---|
| G1 | Вложенные операции теряли внешнюю метку | `begin` перезаписывал `currentLabel`; `end` обнулял оба | исправлено |
| G2 | UIKit-вызов из фоновой очереди на каждом событии | `applicationState` внутри `queue.async` | исправлено |
| G3 | Стоимость появления новой строки не измерялась | нет фазы; `Markdown Parse` = 0.1 мс p90 | добавлено |
| G4 | Память не измерялась на границах сценариев | `MemoryFootprint.currentBytes()` существовал, но не вызывался | добавлено |
| G5 | Memory pressure не фиксировался | нет observer на `didReceiveMemoryWarning` | добавлено |
| G6 | Нет способа сравнить Cache Write ON/OFF на одной сборке | запись безусловна | добавлен флаг |
| G7 | `acknowledge` переписывает JSONL целиком | `HermexLoggerQueue.acknowledge` | **не исследовано** |
| G8 | MainActor queue latency не измеряется | публичного API нет | **не выполнимо** без Instruments |
| G9 | Нет счётчика потерянных событий при 413/offline | `batchLimit` адаптируется, потери не считаются | **не сделано** |

---

## 4. Стоимость самой телеметрии (что известно и что нет)

| Компонент | Известная стоимость | Чем измерено |
|---|---|---|
| `HermexLogger.log` | одна сборка словаря + `queue.async` | чтение кода; **не измерено** |
| `TelemetryEventQueue.enqueue` | append ~1.1 КБ на событие, cap 10 000 | комментарий в коде; **не измерено** |
| `acknowledge` | rewrite файла | **не измерено** |
| `PhaseTelemetry.end` | lock + запись Double | **не измерено** |
| `RowBuildProbe.sample` | lock + инкремент, 1 событие на 10 строк | замер появится после сборки |
| `MemoryFootprint.sample` | один `task_info` syscall на границу | замер появится после сборки |

Честная формулировка: **overhead телеметрии в 4.5.3 не измерен**, потому что для этого
нужен работающий билд. Пункт 11 ТЗ остаётся открытым до runtime-этапа.
