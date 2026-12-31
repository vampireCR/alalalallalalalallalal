# AppleBook v68 — установка

## Что входит
- AppleBook+ без вкладки AI и без локальной Edge Function applebook-ai.
- Wallet: поиск получателя по @username и перевод через серверную RPC.
- Аудио/видеовызовы из шапки личного чата через WebRTC и Supabase Realtime signaling.
- Входящие вызовы, mute, камера, завершение вызова.
- Существующие Stories, Push, Wallet ledger и остальные разделы сохранены.

## 1. SQL
В Supabase → SQL Editor выполните целиком:
`supabase/migrations/20261231_wallet_calls_v68.sql`

Миграция добавляет:
- `ab_wallet_find_recipient(text)` — поиск username;
- `ab_wallet_transfer_username(text,integer,text)` — атомарный перевод баллов по username;
- `ab_call_set_status(uuid,text)` — безопасное изменение состояния звонка;
- триггер уведомления о входящем звонке через существующую таблицу `notifications`.

## 2. Развёртывание функций
Из корня проекта:
```powershell
npx supabase link --project-ref YOUR_PROJECT_REF
npx supabase functions deploy send-push --no-verify-jwt
npx supabase functions deploy cleanup-expired-stories --no-verify-jwt
```
AI-функция удалена из исходников. Чтобы удалить уже развёрнутую функцию:
```powershell
npx supabase functions delete applebook-ai
```
Если CLI не поддерживает `functions delete`, удалите `applebook-ai` через Dashboard → Edge Functions → функция → Delete.

## 3. GitHub Pages
Загрузите содержимое корня репозитория, включая `index.html`, `applebook-v63.js`, `applebook-calls.js`, `applebook-push.js`, `sw.js`, `cloud.js`, CSS, assets и папку `supabase`.
Не загружайте `.temp`, `.env`, ключи, `service_role` и приватный VAPID key.

## 4. Push
Нужны Edge Function Secrets: `VAPID_PUBLIC_KEY`, `VAPID_PRIVATE_KEY`, `VAPID_SUBJECT`, `PUSH_WEBHOOK_SECRET`. Публичный VAPID-ключ в `index.html` должен совпадать с серверной парой. При смене пары существующие browser subscriptions нужно будет переподписать.

## 5. Звонки — важное ограничение
Клиентский WebRTC использует публичные STUN-серверы Google. Это позволяет проверить звонки в типовых сетях, но не гарантирует соединение между всеми NAT/мобильными сетями. Для production-надёжности настройте TURN-сервер (например, coturn или управляемый TURN-провайдер) и добавьте его URL/учётные данные в `rtcConfig` файла `applebook-calls.js`. Не используйте публичные неизвестные TURN credentials.

Звонки требуют HTTPS, разрешения микрофона/камеры и двух одновременно вошедших аккаунтов. Групповые звонки не реализованы.

## 6. Проверка
- Wallet: поиск `@username`, отправка 1 балла между двумя тестовыми аккаунтами; проверьте ledger и баланс.
- Calls: откройте личный чат, нажмите телефон/видео на обоих аккаунтах, примите вызов, проверьте звук/видео, mute и завершение.
- Push: включите подписку на двух аккаунтах/устройствах, отправьте сообщение, проверьте Edge Function Logs `send-push`.

## Честный статус
Код проверен статически (`node --check`). Реальную работу WebRTC, push-доставку и SQL-миграцию нельзя подтвердить без выполнения в твоём Supabase и теста с двумя устройствами. TURN пока не настроен.
