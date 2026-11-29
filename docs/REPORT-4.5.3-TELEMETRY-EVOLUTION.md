# HermeX Plus 4.5.3 — Telemetry Evolution: Report (§14)

База: `89923e6b` (4.5.2). Цель: 4.5.3. Режим: аудит → точечные изменения → измерения.
**Статус документа: предварительный.** Составлен до компиляции и runtime-проверок,
поэтому ни одна строка ниже не помечена как «готово».

---

## 1. Категории статуса

### A. Implemented / compiled (CI verified)

`unit-build: success` — **типы проверены компилятором**, не только синтаксис.
`Package IPA: success`. Run `46287954325`, SHA `96f4c6dc`, версия 4.5.3.

Две ошибки компиляции были найдены CI и исправлены отдельными коммитами:
1. `ChatTranscriptView.swift:510` — `content` у `ChatMessage` опциональный; пробе нужен
   только размер для корреляции, поэтому `content?.count ?? 0` (коммит `c0ee32da`).
2. `HeavyOperationTrackerNestingTests` — не хватало `@testable import HermesMobile`
   (коммит `96f4c6dc`).

### A0. Implemented / syntax verified (до компиляции)

Синтаксис проверен парсером `tree-sitter-swift`: 0 узлов `ERROR`.

| # | Изменение | Файл | Дефект/задача |
|---|---|---|---|
| 1 | `HeavyOperationTracker` переведён с одной пары `(label, start)` на стек; `snapshot()` отдаёт путь `A > B` | `MainThreadWatchdog.swift` | §8.1 — потеря внешней метки при вложенности |
| 2 | `currentPathForTesting`, `currentLabelForTesting` читают верхушку стека | `MainThreadWatchdog.swift` | тестируемость |
| 3 | `HermexLogger` больше не читает `UIApplication.applicationState` из очереди: значение кэшируется, обновляется на main по `didBecomeActive`/`willResignActive`, есть `deinit` для обоих observer'ов | `HermexLogger.swift` | §8.2 — UIKit из фона |
| 4 | Новая фаза `transcriptRowBuild` + `RowBuildProbe` (sampling 1 из 10, lock + инкремент) | `Config/PhaseTelemetry.swift` | §3 — невидимая стоимость строки |
| 5 | `RowAppearanceProbe` (ViewModifier): время от построения строки до `onAppear`, только первое появление | `Features/Chat/ChatTranscriptView.swift` | §3 |
| 6 | `MemoryFootprint.notePeak`/`peakBytesObserved`/`sample(_:messages:)` | `MainThreadWatchdog.swift` | §4 |
| 7 | `MemoryFootprint.sample` в границах `session.load` и `stream.end` | `ChatViewModel.swift` | §4 |
| 8 | Observer `didReceiveMemoryWarningNotification` → `memory.warning` | `HermesMobileApp.swift` | §4 |
| 9 | `CacheWriteExperiment.isDisabled` (UserDefaults `hermex.cacheWriteDisabled`), проверяется только в `cacheMessagesInBackground` | `MainThreadWatchdog.swift`, `ChatViewModel.swift` | §5 — ON/OFF на одной сборке |
| 10 | `HeavyOperationTrackerNestingTests` — 5 тестов на вложенность, unbalanced `end`, фон | `HermesMobileTests/…NestingTests.swift` | §13.7 |
| 11 | Тест-файл добавлен в pbxproj (build file, file ref, group, Sources) | `project.pbxproj` | сборка тестов |

### B. Implemented / runtime unverified

Код есть, синтаксис чист, **поведение не подтверждено**. Ни один пункт нельзя
считать работающим до прогона на устройстве.

| # | Что | Почему unverified |
|---|---|---|
| 1 | Типы всех 11 изменений | компилятор не запускался |
| 2 | `PhaseTelemetry.shared.record(.transcriptRowBuild, …)` — сигнатура и доступность | не проверено компилятором |
| 3 | Порядок `@State` в `ViewModifier` и живость `createdAt` между пересчётами body | требуется runtime |
| 4 | Sampling 1 из 10 действительно даёт ~10 % строк | требуется прогон |
| 5 | `onAppear` срабатывает один раз на строку при прокрутке | требуется устройство |
| 6 | `MemoryFootprint.sample` не искажает кадры на границах | требуется замер |
| 7 | `cachedIsForeground` корректен при старте приложения в фоне (BGTask) | требует сценария |
| 8 | 5 новых тестов проходят | XCTest не запускался |
| 9 | Флаг `cacheWriteDisabled` реально отключает запись и не ломает кэш | требуется сценарий |

### C. Not implemented

| # | Пункт ТЗ | Статус | Причина |
|---|---|---|---|
| 1 | §6 полная корреляция hitch ↔ span | частично | hitch получает путь операции, но не `spanId`; привязка не реализована |
| 2 | §7 MainActor queue diagnostics | не сделано | публичного API для queue latency нет; нужен отдельный дизайн |
| 3 | §8.3 аудит `TelemetryEventQueue` (стоимость `acknowledge`, backlog) | не сделано | требует профилирования на устройстве |
| 4 | §9 воспроизводимые сценарии (10 шт.) | не сделано | требуют сборки и устройства |
| 5 | §10 diagnostic recommendations (`Diagnostic ID … Confidence`) | не сделано | сознательно после данных |
| 6 | §11 overhead телеметрии | не сделано | требует работающего билда |
| 7 | §5 сам эксперимент ON/OFF | механизм готов, прогона нет | требует сборки |
| 8 | §4 сценарии 350 / 1000 сообщений | не прогнаны | требуют сборки |
| 9 | §3 замер layout новых элементов | инструмент готов, данных нет | требует сборки |

---

## 2. Ограничения измерений (обязательная фиксация)

1. **`Transcript Row Build` — не layout.** Он покрывает построение view, вычисление body
   и layout-проход до `onAppear`. Разделить body и CoreText layout без Instruments
   невозможно. Любая формулировка «layout = N мс» по этому событию была бы ложью.
2. **Пик памяти — нижняя оценка.** Публичного API для истинного пика нет; отслеживается
   максимум из наблюдённых сэмплов. Реальный пик может быть выше.
3. **Sampling 10 % неоднороден по времени.** Детерминированный счётчик даёт равномерность
   по строкам, но не по сценариям: редкие сценарии могут не попасть в выборку.
4. **`onAppear` — прокси, а не кадр.** Между `onAppear` и фактической отрисовкой кадра
   есть задержка, которую этот прибор не видит.
5. **`Cache Write OFF` меняет поведение кэша.** При выключенной записи сессия после
   перезапуска будет пустой. Это допустимо только в контролируемом прогоне и не должно
   попасть в production-конфигурацию.
6. **Время выполнения ≠ время ожидания ≠ задержка.** Ни один прибор 4.5.3 не измеряет
   queue latency и время ожидания в очереди MainActor.
7. **Серверная сторона не проверялась.** Доставка в `:8912` считалась работающей по
   предыдущим версиям; в 4.5.3 не проверялась.

---

## 3. Риски

| Риск | Вероятность | Последствие | Смягчение |
|---|---|---|---|
| Ошибка типов в новых вызовах | средняя | CI не соберёт | precheck прошёл; ждём компилятор |
| `@State` в `ViewModifier` меняет identity строки | низкая | лишние перерисовки, jank | `.id(renderID)` стоит после модификатора |
| Sampling даёт заметный overhead | низкая | ухудшение плавности | lock + инкремент; сравнение с/без после сборки |
| `MemoryFootprint.sample` в `stream.end` на main | низкая | микро-задержка | один syscall, boundary-only |
| `cachedIsForeground` неверен при старте в фоне | низкая | события помечены `background: true` | документировано как ограничение |
| Флаг OFF попадёт в production | низкая | пустой кэш после перезапуска | default false; только ручной запуск |
| `snapshot()` удлинил `heavyOp` | нулевая | ничего | поле строковое |

**Blast radius изменений:** только телеметрия и один guard в записи кэша. UI, сеть,
модели данных, миграции — не тронуты. Единственное поведенческое изменение —
`cacheMessagesInBackground` может быть отключён флагом (по умолчанию включён).

---

## 4. Read-only review текущего diff (Swift concurrency / isolation)

Проведён до документации, по фактическому diff.

| Объект | Замечание | Вердикт |
|---|---|---|
| `HeavyOperationTracker.stack` | `static var` под `NSLock`; `begin`/`end` под `guard Thread.isMainThread` | корректно; единственный писатель — main |
| `stack.append` в hot path | возможна аллокация при росте | приемлемо: массив мал, capacity растёт редко |
| `snapshot()` при freeze | `map` + `joined` — аллокация | приемлемо: только при freeze |
| `MemoryFootprint.observedPeak` | `nonisolated(unsafe)` под `peakLock` | корректно; в проекте `nonisolated(unsafe)` уже используется |
| `MemoryFootprint.sample` | `task_info` syscall на main | boundary-only, не горячий путь |
| `HermexLogger.cachedIsForeground` | пишется в `init` (main) и на `queue`; читается только на `queue` | корректно после инициализации; старт в фоне — ограничение |
| `deinit` в `HermexLogger` | у `static let shared` не вызывается | безвредно; оставлено для тестов |
| `RowAppearanceProbe` (`ViewModifier`) | `@State` + `onAppear`; применён **после** `.equatable()` и **до** `.id(renderID)` | identity задаётся `.id`, state сбрасывается вместе со строкой — ожидаемо |
| Повторный `onAppear` | сначала измерял и повторные появления → завышение | **исправлено**: только первое появление |
| `PhaseTelemetry.record` | потокобезопасен, без вложенности по ключу | в отличие от `begin/end`, не перезаписывает |

**Найденный и исправленный в ходе review дефект:** повторный `onAppear` в `LazyVStack`
давал бы «время с момента построения», включая всё время вне окна — то есть шум,
не связанный с layout.

---

## 5. Что дальше (порядок не переставляется)

1. Bump `VERSION`/`Version.xcconfig` → 4.5.3, секция CHANGELOG.
2. `pipeline-precheck.py`.
3. Commit + push.
4. CI: `unit-build` → тесты → `Package IPA`.
5. Только после зелёной сборки:
   - Cache ON/OFF на одном билде;
   - memory на 350 / 1000 сообщений;
   - `Transcript Row Build` на прокрутке в новые элементы;
   - overhead телеметрии (сравнение с выключенными пробами).
6. Каждое измерение — в этот отчёт, с указанием, что подтверждено, а что нет.

**До выполнения пунктов 1–5 проект не считается готовым.**
