# 07 — IPA Provenance

Данные: `evidence/current/ipa-provenance.json`

| Параметр | Значение |
|---|---|
| Файл | `HermexPlus-4.5.4.ipa` |
| Размер | 54 007 347 B |
| SHA-256 | `b911db24e54908ea2c3d5734612580880442bed7e952cbaf245faa02206df08d` |
| Bundle ID | `com.braintimebox.hermexplus` |
| Version | 4.5.4 |
| Build | 202611292050 |
| Commit SHA | `f76525f3` |
| Workflow run | `46307116157` |
| Xcode | 26.6 |
| Build configuration | Release (device), `CODE_SIGNING_ALLOWED=NO` |

## Три статуса (не взаимозаменяемы)

| Статус | Значение | Здесь |
|---|---|---|
| Build Success | проект собрался | **YES** |
| IPA Package Success | артефакт сформирован | **YES** |
| Code Signed | подпись валидна | **NO** |
| Device Runtime Verified | установлен и запущен | **NO** |

## Формулировка, которую использовать нельзя

«IPA готов к установке». Артефакт собран и упакован, но не подписан: `CODE_SIGNING_ALLOWED=NO`
означает отсутствие подписи, а значит установка возможна только после внешней подписи
(SideStore/AltStore). Это ограничение CI, а не дефект сборки.
