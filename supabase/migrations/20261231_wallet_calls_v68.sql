-- AppleBook v68: username-based wallet gifts and protected call state transitions.
-- Run once in Supabase SQL Editor. Safe to re-run.

-- Usernames must resolve to exactly one account. Stop safely if legacy duplicates exist.
DO $$
BEGIN
  IF EXISTS (
    SELECT 1 FROM public.profiles
    WHERE username IS NOT NULL AND trim(username) <> ''
    GROUP BY lower(trim(username)) HAVING count(*) > 1
  ) THEN
    RAISE EXCEPTION 'Duplicate usernames exist in public.profiles. Resolve duplicates before applying the v68 migration.';
  END IF;
END;
$$;
CREATE UNIQUE INDEX IF NOT EXISTS profiles_username_lower_unique
ON public.profiles (lower(trim(username)))
WHERE username IS NOT NULL AND trim(username) <> '';

CREATE OR REPLACE FUNCTION public.ab_wallet_find_recipient(p_query text)
RETURNS TABLE(user_id uuid, username text, display_name text)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = ''
AS $$
  SELECT p.id, p.username,
         COALESCE(NULLIF(p.app_data->>'displayName',''), NULLIF(p.app_data->>'full_name',''), p.username)
  FROM public.profiles p
  WHERE auth.uid() IS NOT NULL
    AND length(trim(coalesce(p_query,''))) BETWEEN 2 AND 40
    AND lower(regexp_replace(coalesce(p.username,''), '^@', '')) LIKE lower(regexp_replace(trim(p_query), '^@', '')) || '%'
    AND p.id <> auth.uid()
  ORDER BY lower(p.username)
  LIMIT 8;
$$;
REVOKE ALL ON FUNCTION public.ab_wallet_find_recipient(text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.ab_wallet_find_recipient(text) TO authenticated;

CREATE OR REPLACE FUNCTION public.ab_wallet_transfer_username(
  p_recipient_username text,
  p_points integer,
  p_gift_note text DEFAULT ''
) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  sender uuid := auth.uid();
  recipient uuid;
  normalized text := lower(regexp_replace(trim(coalesce(p_recipient_username,'')), '^@', ''));
BEGIN
  IF sender IS NULL THEN RAISE EXCEPTION 'Authentication required'; END IF;
  IF normalized !~ '^[a-z0-9_.]{2,40}$' THEN RAISE EXCEPTION 'Enter a valid @username'; END IF;
  IF p_points IS NULL OR p_points < 1 OR p_points > 1000 THEN RAISE EXCEPTION 'Invalid points amount'; END IF;
  SELECT id INTO recipient FROM public.profiles WHERE lower(username)=normalized LIMIT 1;
  IF recipient IS NULL THEN RAISE EXCEPTION 'User not found'; END IF;
  IF recipient=sender THEN RAISE EXCEPTION 'You cannot send points to yourself'; END IF;
  INSERT INTO public.ab_wallet_accounts(user_id,balance) VALUES(sender,0),(recipient,0) ON CONFLICT(user_id) DO NOTHING;
  PERFORM 1 FROM public.ab_wallet_accounts WHERE user_id IN (sender,recipient) ORDER BY user_id FOR UPDATE;
  UPDATE public.ab_wallet_accounts SET balance=balance-p_points,updated_at=now() WHERE user_id=sender AND balance>=p_points;
  IF NOT FOUND THEN RAISE EXCEPTION 'Insufficient wallet balance'; END IF;
  UPDATE public.ab_wallet_accounts SET balance=balance+p_points,updated_at=now() WHERE user_id=recipient;
  INSERT INTO public.ab_wallet_ledger(user_id,delta,reason) VALUES
    (sender,-p_points,'Gift sent to @'||normalized||': '||left(coalesce(p_gift_note,''),70)),
    (recipient,p_points,'Gift received from @'||coalesce((SELECT username FROM public.profiles WHERE id=sender),'member'));
  INSERT INTO public.notifications(user_id,title,body,kind)
  VALUES(recipient,'Подарок в AppleBook Wallet','Тебе отправили баллы.','wallet_gift');
END;
$$;
REVOKE ALL ON FUNCTION public.ab_wallet_transfer_username(text,integer,text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.ab_wallet_transfer_username(text,integer,text) TO authenticated;

CREATE OR REPLACE FUNCTION public.ab_call_set_status(p_call_id uuid, p_new_status text)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE actor uuid := auth.uid(); c public.ab_call_sessions%ROWTYPE;
BEGIN
  IF actor IS NULL THEN RAISE EXCEPTION 'Authentication required'; END IF;
  IF p_new_status NOT IN ('accepted','rejected','ended','missed') THEN RAISE EXCEPTION 'Invalid call status'; END IF;
  SELECT * INTO c FROM public.ab_call_sessions WHERE id=p_call_id FOR UPDATE;
  IF NOT FOUND OR actor NOT IN (c.caller_id,c.callee_id) THEN RAISE EXCEPTION 'Call not found or not a participant'; END IF;
  IF p_new_status IN ('accepted','rejected','missed') AND (actor<>c.callee_id OR c.status<>'ringing') THEN
    RAISE EXCEPTION 'Only the recipient can answer or reject a ringing call';
  END IF;
  IF p_new_status='ended' AND (c.status NOT IN ('ringing','accepted')) THEN RAISE EXCEPTION 'Call is already finished'; END IF;
  UPDATE public.ab_call_sessions SET status=p_new_status,
    ended_at=CASE WHEN p_new_status IN ('ended','rejected','missed') THEN now() ELSE ended_at END
  WHERE id=p_call_id;
END;
$$;
REVOKE ALL ON FUNCTION public.ab_call_set_status(uuid,text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.ab_call_set_status(uuid,text) TO authenticated;

-- Notify the callee through the existing notifications -> send-push pipeline.
CREATE OR REPLACE FUNCTION public.ab_notify_incoming_call()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE caller_name text;
BEGIN
  SELECT COALESCE(NULLIF(username,''),'Пользователь') INTO caller_name FROM public.profiles WHERE id=NEW.caller_id;
  INSERT INTO public.notifications(user_id,title,body,kind)
  VALUES(NEW.callee_id,'Входящий звонок',caller_name||CASE WHEN NEW.media_kind='video' THEN ' звонит по видео.' ELSE ' звонит тебе.' END,'incoming_call');
  RETURN NEW;
END;
$$;
DROP TRIGGER IF EXISTS ab_call_push_notify ON public.ab_call_sessions;
CREATE TRIGGER ab_call_push_notify AFTER INSERT ON public.ab_call_sessions
FOR EACH ROW EXECUTE FUNCTION public.ab_notify_incoming_call();

GRANT SELECT, INSERT ON public.ab_call_sessions, public.ab_call_signals TO authenticated;
