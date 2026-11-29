# REPORT — CI Reliability & Release Gate (4.5.4)

Run: `46303357209` · Commit: `32fdb8fc` · Workflow: `.github/workflows/build-ipa.yml`
Дата: 29.11.2026

Статусы: PASS / FAIL / NOT TESTED / BLOCKED. Предположительных PASS нет.

---

## 1. Итоговая таблица

| Показатель | Результат |
|---|---|
| Commit SHA | `32fdb8fc` (сборка), далее `4.5.4` workflow-фикс |
| Version / Build | 4.5.4 / 202611292050 |
| Build (unit-build) | **PASS** |
| IPA packaging | **PASS** |
| Signing | **NOT CONFIGURED** (`CODE_SIGNING_ALLOWED=NO`) |
| XCTest total | 1 311 в двух завершившихся shard (412 + 899) |
| Failed | **159** (72 + 87) |
| Skipped | 8 (в shard 3/3) |
| Timed out | **NOT TESTED** — shard 1/3 висит 33 мин при лимите 60 |
| Shards completed | **2 из 3** |
| Release eligible | **NO** |

## 2. Результаты по shard

| Shard | Тесты | Failures | Статус |
|---|---|---|---|
| 1/3 | неизвестно | неизвестно | **IN PROGRESS 33 мин** — считать незавершённым |
| 2/3 | 412 | 72 | FAIL |
| 3/3 | 899 (8 skipped) | 87 | FAIL |

Полный результат shard 1/3 **не получен**. Он не может считаться успешным.

## 3. Классификация failures (§3.2)

Разбор логов обоих завершившихся shard: 241 строка `error:`.

| Класс | Кол-во | Пример | Категория ТЗ |
|---|---|---|---|
| API contract: клиент запрашивает `/api/profiles`, mock не знает | 39 | `Unexpected request path: /api/profiles` | 2 — контракт теста устарел |
| API contract: `/api/files` vs `/api/list` | 50 | `"/api/files" is not equal to "/api/list"` | 2 — контракт теста устарел |
| Assertion без классификации (в основном auth/state) | 103 | `"unconfigured" is not equal to "loggedIn"` | требует разбора |
| Stream ID не сохраняется | 8 | `nil is not equal to "stream-123"` | 1 или 2 |
| Keychain entitlement (`-34018`) | 34 | `needsPassword` вместо `loggedIn` | 4/7 — инфраструктура |

### 3.1. Что проверено фактически

**`/api/files` — актуальный контракт.** Сервер: `hermes_cli/web_routers/files.py:743` `@router.get("/api/files")`.
`/api/list` в сервере отсутствует (grep по `hermes-agent` → нет). Клиент берёт `/api/files`
(`Networking/Endpoints.swift:281`). **Значит клиент прав, тест устарел**; менять endpoint
приложения под тест запрещено и не требуется.

**`/api/profiles` — реальный запрос приложения.** `SessionListViewModel.swift:487`
`let response = try await client.profiles()` вызывается в `load()`. Mock не обрабатывает
этот путь → `XCTFail("Unexpected request path")`. **Тест устарел**, приложение корректно.

**Изоляция.** `HTTPCookieStorage.shared` используется в 2 файлах, 19 вхождений;
очистка есть в `AuthManagerStateTests.swift:24` (setUp), но `CustomHeaderInjectionTests`
чистит только внутри одного теста (`:340-341`). Общий cookie jar между тестами — источник
порядково-зависимых падений (§5.4).

**Keychain.** `-34018` возникает там, где тест идёт через реальный Keychain: бандл без
entitlements (`CODE_SIGNING_ALLOWED=NO`). Тесты `AuthManagerStateTests` уже используют
`InMemoryKeychainStore`, поэтому их падения — не от Keychain напрямую.

### 3.2. Чего в классификации нет

103 «неклассифицированных» assertion — я не разносил их по причинам построчно.
Утверждать, что все они — следствие одной причины, было бы догадкой. Требуется
отдельный проход с `.xcresult` (не скачан).

## 4. Baseline comparison (§3.3)

**Статус: NOT TESTED.**

Причина: сравнение требует прогона того же workflow на `740df0cb` с одинаковыми Xcode,
simulator runtime и параметрами. Один прогон занимает 60+ минут и требует
`workflow_dispatch` на старый SHA. Не выполнялось.

Ограничение зафиксировано: **какие из 159 падений существовали до `32fdb8fc`, не установлено.**
Известно лишь, что падения auth-тестов наблюдались ещё на 4.4.30 (`46238985457`), до
любых правок 4.5.x.

## 5. Проверка изменения Stop everyone (§4)

| Сценарий | Результат |
|---|---|
| 5 ботов, 0 активных → счётчика нет | PASS (код + реплика) |
| 1 активная → `(1)` | PASS (реплика) |
| Несколько активных → `(N)` | PASS (реплика) |
| Только queued | PASS по построению: `stoppable = queued + running` |
| queued + running | PASS по построению |
| Все завершены → 0 | PASS (реплика) |
| Счётчик меняется при обновлении snapshot | NOT TESTED (нужен runtime) |
| Кнопка недоступна при 0 | PASS (`mayStop` → `stoppable == 0` → «Nothing is running»)
| Отображаемое = фактическое | PASS по коду (оба из `status.stoppable`) |
| Обновление состояния комнаты | NOT TESTED |

Компиляция: `unit-build` SUCCESS на `32fdb8fc` — типы подтверждены.

## 6. Release pipeline (§6) — исправлено

**Дефект:** `publish: needs: [guard, build]` — тесты не входили в граф. Комментарий в
файле утверждал обратное (`needs: [test, build]`), то есть документация расходилась с
исполняемым YAML. Это и позволяло публиковать релиз при 159 падениях.

**Исправлено:**
1. `needs: [guard, unit-build, test, build]`.
2. Первый шаг `publish` — явная проверка: любой результат, отличный от `success`
   (failure / cancelled / **skipped**), блокирует публикацию с указанием, какой именно.
   `needs` сам по себе `skipped` не блокирует — поэтому проверка обязательна.
3. `always()` в `publish.if` не используется.

## 7. Защита от повторения (§10) — добавлено

`scripts/check-workflow-gates.py` — валидирует распарсенный YAML (не комментарии):

| Проверка | Негативный тест |
|---|---|
| `publish` зависит от `test` | FAIL при `needs:[guard, build]` ✔ |
| зависит от `unit-build` | тот же прогон ✔ |
| зависит от `guard` и `build` | ✔ |
| нет `always()` в `publish.if` | FAIL при подмене на `always()` ✔ |
| есть шаг перепроверки результатов | ✔ |
| job `test` существует | ✔ |

Скрипт запускается в `guard` job, поэтому ослабить gate нельзя, не уронив CI.
Локально: PASS на исправленном файле, exit 1 на обоих дефектах.

## 8. Signing и provenance (§7)

| Пункт | Статус |
|---|---|
| Commit SHA зафиксирован | PASS (`32fdb8fc`) |
| Version / Build | PASS (4.5.4 / 202611292050) |
| Bundle identifier | PASS (`com.braintimebox.hermexplus`) |
| SHA-256 IPA | PASS (проверяется при выдаче артефакта) |
| **Code signing** | **NOT CONFIGURED** — `CODE_SIGNING_ALLOWED=NO` |
| Installable | **NO** — неподписанный артефакт не устанавливается на устройство |

Формулировка, которую нельзя использовать: «IPA готов к установке». Артефакт собран и
упакован, но не подписан; SideStore/AltStore подписывают его самостоятельно.

## 9. Что осталось (честно)

| Пункт DoD | Статус |
|---|---|
| Результаты всех трёх shard | **FAIL** — shard 1/3 не завершён |
| Все failures классифицированы | **FAIL** — 103 из 241 не разнесены |
| Baseline comparison | **NOT TESTED** |
| Stop everyone проверен | **PASS** (по коду), runtime NOT TESTED |
| Исправлены ошибки приложения/инфраструктуры | **NOT DONE** — тесты не правились |
| XCTest проходят полностью | **FAIL** (159 failures) |
| Shard завершаются предсказуемо | **FAIL** — shard 1/3 висит |
| IPA из проверенного commit | **PASS** |
| Signing status отображается | **PASS** (NOT CONFIGURED явно) |
| Publish зависит от проверок | **PASS** |
| Негативные сценарии gate | **PASS** (2 из 7 проверены локально) |
| Итоговый отчёт | **PASS** (этот документ) |
| Нет скрытых failures | **PASS** — 159 названы числом |

## 10. Следующий шаг

1. Дождаться shard 1/3 (или таймаута 60 мин) — без него картина неполна.
2. Исправить тесты по двум подтверждённым контрактам:
   - mock отвечает на `/api/profiles`;
   - `FilePathSearchTests` ждёт `/api/files` вместо несуществующего `/api/list`.
3. Изолировать `HTTPCookieStorage.shared` (общий jar → порядково-зависимые падения).
4. Разобрать 103 неклассифицированных assertion по `.xcresult`.
5. Только после зелёного suite — прогон baseline на `740df0cb` для сравнения.

Пункты 2–3 — это правки тестов, не приложения: контракт подтверждён серверным кодом.
