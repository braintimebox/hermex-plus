# 06 — Release Gate Verification

## Локальная проверка (ad-hoc, 10/10 PASS)

| Подставленный результат | Ожидание | Факт |
|---|---|---|
| все `success` | релиз разрешён | exit 0 |
| `test: failure` | заблокирован | exit 1 |
| `test: skipped` | заблокирован | exit 1 |
| `test: cancelled` | заблокирован | exit 1 |
| `BUILD: failure` | заблокирован | exit 1 |
| `UNIT_BUILD: failure` | заблокирован | exit 1 |
| `publish.needs` без `test` | чекер падает | exit 1 |
| `always()` в `publish.if` | чекер падает | exit 1 |

## Проверка в реальном GitHub Actions (Этап F)

| Пункт | Статус | Доказательство |
|---|---|---|
| `publish.needs` содержит все обязательные jobs | **PASS** | `yaml.safe_load` → `['guard','unit-build','test','build']` |
| if-условия публикации | **PASS** | `event_name == 'push' && ref == 'refs/heads/main'`, без `always()` |
| обработка failure/cancelled/skipped | **PASS** | шаг исполнен с подставленными результатами; в CI — `Release guard: SUCCESS` |
| gate использует реальные результаты upstream | **PASS** | `${{ needs.*.result }}` |
| публикация невозможна при незавершённой проверке | **PASS** | `needs` не даёт стартовать publish; при `skipped` — шаг отказа |
| поведение при отсутствии результата job | **PASS по логике**: `skipped` → `!= success` → блок |
| поведение при добавлении новой обязательной job | **NOT TESTED** | новый job не добавлялся; скрипт проверяет фиксированный список |

## Ограничение

`Publish release` в прогонах не запускался вовсе (условие `push`+`main`), поэтому «релиз
заблокирован» подтверждено косвенно: job не стартовал, потому что `needs` не выполнены.
Прямого прогона publish с зелёными тестами не было — тесты ни разу не были зелёными.
