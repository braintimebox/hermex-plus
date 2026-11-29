# 01 — Current CI Status

## Run `46307116157` · SHA `f76525f3`

| Job | Статус | Завершён |
|---|---|---|
| Release guard | **SUCCESS** | 20:33:34Z |
| unit-build | **SUCCESS** | 20:36:34Z |
| Package IPA | **SUCCESS** | 20:35:19Z |
| Test (shard 2/3) | **FAILURE** | 20:47:24Z |
| Test (shard 3/3) | **FAILURE** | 20:47:41Z |
| Test (shard 1/3) | **IN PROGRESS** → отменён | — |
| Publish release | не запускался (needs) | — |

## Метаданные

| Параметр | Значение |
|---|---|
| Branch | `fix/4.4.9-testmock` |
| Remote SHA | `f76525f3` (= local, проверено) |
| Xcode | 26.6 (в логе runner'а) |
| Runner | `macos-26` (из заголовка job) |
| Result bundles | скачаны: `evidence/xcresults/shard2` (73 MB), `shard3` (80 MB) |

## Про shard 1/3

Три прогона подряд (`46303357209`, `46307116157`, ранее `46287954325`) — shard 1/3 не завершается.
Висит >30 минут при `timeout-minutes: 60`. Ни один раз не дошёл до отчёта.
**Статус: UNKNOWN.** Причина не установлена: нет ни `.xcresult`, ни лога завершения.
Это блокирует DoD «все три shard завершились успешно» независимо от остальных правок.
