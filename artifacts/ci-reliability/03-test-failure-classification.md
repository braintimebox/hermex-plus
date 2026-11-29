# 03 — Test Failure Classification

Источник: логи двух завершившихся shard (`evidence/current/shard2-f76525f3.log`, `shard3-...`).

| Класс | Кол-во (до правок) | Кол-во (f76525f3) | Категория |
|---|---|---|---|
| `/api/profiles` не в моках | 39 | 19 | API contract (тест) |
| `/api/profiles/active` не в моках | — | 10 | API contract (тест) |
| `/api/files` vs `/api/list` | 50 | 6 | API contract (тест) |
| `/api/files` unexpected | — | 4 | API contract (тест) |
| Keychain `-34018` | 34 | 71 | ENVIRONMENTAL |
| stream id (`nil` vs `stream-123`) | 8 | 2 | UNKNOWN |
| Прочие assertion | 103 | ~20 | UNKNOWN |

## Расшифровка категорий

**API contract (тест устарел) — 89 → 39.** Подтверждено кодом:
- сервер: `hermes_cli/web_routers/files.py:743` `@router.get("/api/files")`; `/api/list` отсутствует;
- клиент: `Endpoints.swift:278-281` документирует «4.4.13: /api/files; /api/list → 404»;
- клиент: `SessionListViewModel.swift:487` вызывает `client.profiles()` при `load()`.

**ENVIRONMENTAL — 71.** `OSStatus -34018: client has neither application-identifier nor
keychain-access-groups entitlements`. Причина: `CODE_SIGNING_ALLOWED=NO` → тестовый бандл без
entitlements, реальный Keychain недоступен. Тесты, которые инжектят `InMemoryKeychainStore`,
этим не страдают; страдают те, что идут через настоящий store.

**UNKNOWN — stream id, 2.** `nil is not equal to "stream-123"` в `StreamReconnectContractTests`.
Требует `.xcresult` для трассировки; сейчас причина не установлена.

## Что НЕ делалось

Не заменял ожидаемые значения на фактические. Обе правки контрактов обоснованы серверным кодом
и вызовом в продакшн-коде, а не тем, что «так прошло».
