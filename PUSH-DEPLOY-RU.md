# AppleBook Push для GitHub Pages

## Что исправлено
- Supabase Edge Function `send-push` читает `public.ab_push_subscriptions` и JSONB Web Push subscription.
- Использует `VAPID_PUBLIC_KEY`, `VAPID_PRIVATE_KEY`, `VAPID_SUBJECT`, `PUSH_WEBHOOK_SECRET`.
- Принимает только webhook INSERT из `public.notifications` с заголовком `x-webhook-secret`.
- Удаляет недействительные подписки (404/410) и не включает приватный текст личных сообщений в Push.
- Клиент больше не вызывает устаревший `/.netlify/functions/push-send`; отправку запускает триггер `notifications`.

## Важно перед публикацией
1. В Supabase Edge Functions Secrets должны быть заданы `VAPID_PUBLIC_KEY`, `VAPID_PRIVATE_KEY`, `VAPID_SUBJECT`, `PUSH_WEBHOOK_SECRET`.
2. Значение `PUSH_WEBHOOK_SECRET` должно совпадать с секретом, который использует триггер `send-push-notifications` (через `public.ab_notify_send_push`). Не храните секрет в репозитории и не присылайте его в чат.
3. Триггер должен отправлять стандартный Database Webhook payload: `type`, `schema`, `table`, `record`.
4. Сначала разверните функцию в Supabase, затем обновите GitHub Pages из этого проекта.

## PowerShell
Откройте PowerShell в корне распакованного проекта:

```powershell
npx supabase link --project-ref tzkxujrjrhyqxgzytaex
npx supabase functions deploy send-push --no-verify-jwt
```

Функция не использует JWT Supabase пользователя: доступ защищён отдельным `PUSH_WEBHOOK_SECRET` в webhook-заголовке.

## Проверка
Создайте уведомление реальным действием в приложении (например, сообщением между двумя тестовыми аккаунтами), затем проверьте Edge Functions → send-push → Logs. В ответе ожидается `success: true`, `sent` больше нуля, если у получателя есть активная подписка.
