# 04 — Root Cause Analysis

## RCA-1 · `/api/list` (устаревший тест) — VERIFIED
Клиент перешёл на `/api/files` в 4.4.13 (комментарий в `Endpoints.swift:279-281`), сервер
существует только как `/api/files`. Тесты продолжали ждать `/api/list`.
**Класс:** API contract, тест. **Исправлено:** 5 файлов.

## RCA-2 · `/api/profiles` в моках — VERIFIED
`SessionListViewModel.load()` сначала обновляет профили (`:487`), поэтому первый запрос —
`/api/profiles`. Моки знали только `/api/sessions` → `XCTFail("Unexpected request path")`.
**Класс:** test mock. **Исправлено:** 30 default-ветвей в `SessionListMutationTests`.

## RCA-3 · Keychain `-34018` — VERIFIED (environment)
Тестовый бандл не имеет entitlements (`CODE_SIGNING_ALLOWED=NO`), Keychain возвращает `-34018`.
**Класс:** CI configuration. **Не исправлено:** требует либо подписи тест-бандла, либо перевода
всех auth-тестов на `InMemoryKeychainStore`. Второе — правка тестов, не приложения.

## RCA-4 · shard 1/3 не завершается — UNKNOWN
Три прогона, ноль завершений, ноль `.xcresult`. Гипотезы (не подтверждены): тест без таймаута,
ожидание сети, deadlock. **Не выдаю гипотезу за причину.**

## RCA-5 · Stream id не сохраняется — UNKNOWN
2 assertion в `StreamReconnectContractTests`. Не исследовано до конца: нужен `.xcresult`
(скачан, но `xcresulttool` доступен только на macOS).

## RCA-6 · 88 vs 87 в shard 3/3 — UNKNOWN
На `32fdb8fc` было 87, на `f76525f3` стало 88 при том, что правки shard 3/3 касались только
`/api/list`. Либо флейк, либо сдвиг распределения тестов между shard (matrix пересобирается
по списку). Требует двух последовательных прогонов.
