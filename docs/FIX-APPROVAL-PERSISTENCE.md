# FIX — Approval Persistence

## 1. Механика (VERIFIED, чтение исходника)

**Создание и хранение.** Подтверждение живёт в authority сессии как prompt с
`prompt_id`. В снимке оно отдаётся так:
```
session_hosted_rpc.py:254-259
  prompt = next(p for p in snapshot.prompts if p.get('kind') == 'approval')
  result.update(status='waiting_for_approval',
                pending_approval={**prompt, 'request_id': prompt['prompt_id'],
                                  'choices': [c for c in prompt['choices'] if c in {'once','deny'}]})
```

**Ответ.**
```
:301-310  _approve(params):
            prompt = next(p for p in snapshot.prompts
                          if p.get('prompt_id') == params['request_id'] and p.get('kind')=='approval')
            if prompt is None: raise AuthorityRefusal('stale_generation')
            return await authority.respond(..., request_id=params['request_id'], {'choice': ...})
```

**Ключевой вывод:** адресация идёт по `request_id` (`prompt_id`), **не** по
идентификатору соединения. Подтверждение переживает разрыв WebSocket на серверной
стороне.

## 2. Где возникает «same connection»

Строка «Answer the request in Hermes Desktop on this same connection» отсутствует в
`~/.hermes` (`grep` по всем `.py/.ts/.js` → пусто). Значит она из клиента Hermes
Desktop. Его исходников у нас нет.

**Статус: PARTIAL.** Утверждать «клиент привязывает approval к соединению» я не могу —
это гипотеза, объясняющая симптом, но не доказанная.

## 3. Что требуется от клиента (требование, не факт)

После reconnect:

1. Запросить snapshot (`attach`, history=false) — сервер вернёт актуальный
   `pending_approval`, если он ещё действителен.
2. Показать **существующую** карточку с тем же `request_id`.
3. Если сервер вернул `null` — снять карточку, не предлагать действие.
4. Ответ отправлять `request_id`, полученный из snapshot, а не локально сохранённый.

Hermex Plus уже запрашивает snapshot при подключении и берёт `pending_approval`
оттуда (`BotConversation.swift:957-973`), то есть ведёт себя по пунктам 1–4.

## 4. Дубликаты при Retry (§5.4)

Проверено в нашем клиенте: `mayResend` требует сохранённый `uncertainSend`, а
`maySend` блокируется при `localOperation`/`uncertainSend`. Повторная отправка
возможна только для не подтверждённого сообщения — то есть это resend того же
сообщения, а не новая операция.

**NEW (не проверено):** создаёт ли Retry новую approval-карточку. Чтобы проверить,
нужен прогон с обрывом во время отправки — сценарий из §8 ТЗ, NOT RUN.

## 5. Что изменено

Ничего. Серверная часть корректна, клиентская — вне досягаемости. Единственное
изменение в этой задаче касается подписи кнопки Stop.
