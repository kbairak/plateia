-- 0004_push_notifications.sql — Web Push subscriptions, message trigger, ageing.
CREATE EXTENSION IF NOT EXISTS pg_net;

-- One row per browser/device subscription. RPC-only for client roles.
CREATE TABLE IF NOT EXISTS public.push_subscriptions(
  user_id uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  endpoint text NOT NULL UNIQUE,
  p256dh text NOT NULL,
  auth text NOT NULL,
  platform text NOT NULL DEFAULT 'web',
  created_at timestamptz NOT NULL DEFAULT now(),
  last_seen timestamptz NOT NULL DEFAULT now()
);

CREATE INDEX IF NOT EXISTS push_subscriptions_user_last_seen_idx ON public.push_subscriptions(user_id, last_seen);

CREATE INDEX IF NOT EXISTS push_subscriptions_last_seen_idx ON public.push_subscriptions(last_seen);

ALTER TABLE public.push_subscriptions ENABLE ROW LEVEL SECURITY;

REVOKE ALL ON TABLE public.push_subscriptions FROM public, anon, authenticated;

-- Save/upsert the caller's subscription by endpoint. A device signing into a
-- different account re-owns its endpoint row instead of duplicating it.
CREATE OR REPLACE FUNCTION public.save_push_subscription(p_endpoint text, p_p256dh text, p_auth text, p_platform text DEFAULT 'web')
  RETURNS void
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path = public, extensions, pg_temp
  AS $$
DECLARE
  v_uid uuid := auth.uid();
BEGIN
  IF v_uid IS NULL THEN
    RAISE EXCEPTION 'not_authenticated'
      USING ERRCODE = '28000';
  END IF;
  IF p_endpoint IS NULL OR p_endpoint !~ '^https://' OR char_length(p_endpoint) > 2048 THEN
    RAISE EXCEPTION 'invalid_subscription'
      USING ERRCODE = '22023';
  END IF;
  IF p_p256dh IS NULL OR char_length(btrim(p_p256dh)) = 0 OR char_length(p_p256dh) > 512 THEN
    RAISE EXCEPTION 'invalid_subscription'
      USING ERRCODE = '22023';
  END IF;
  IF p_auth IS NULL OR char_length(btrim(p_auth)) = 0 OR char_length(p_auth) > 512 THEN
    RAISE EXCEPTION 'invalid_subscription'
      USING ERRCODE = '22023';
  END IF;
  IF p_platform IS NULL OR p_platform !~ '^[a-z0-9_-]{1,20}$' THEN
    RAISE EXCEPTION 'invalid_subscription'
      USING ERRCODE = '22023';
  END IF;

  INSERT INTO public.push_subscriptions(user_id, endpoint, p256dh, auth, platform, created_at, last_seen)
    VALUES (v_uid, p_endpoint, btrim(p_p256dh), btrim(p_auth), p_platform, now(), now())
  ON CONFLICT (endpoint)
    DO UPDATE SET
      user_id = EXCLUDED.user_id,
      p256dh = EXCLUDED.p256dh,
      auth = EXCLUDED.auth,
      platform = EXCLUDED.platform,
      last_seen = now();
END
$$;

CREATE OR REPLACE FUNCTION public.delete_push_subscription(p_endpoint text)
  RETURNS void
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path = public, extensions, pg_temp
  AS $$
DECLARE
  v_uid uuid := auth.uid();
BEGIN
  IF v_uid IS NULL THEN
    RAISE EXCEPTION 'not_authenticated'
      USING ERRCODE = '28000';
  END IF;
  DELETE FROM public.push_subscriptions s
  WHERE s.endpoint = p_endpoint
    AND s.user_id = v_uid;
END
$$;

REVOKE ALL ON FUNCTION public.save_push_subscription(text, text, text, text) FROM public, anon;

GRANT EXECUTE ON FUNCTION public.save_push_subscription(text, text, text, text) TO authenticated;

REVOKE ALL ON FUNCTION public.delete_push_subscription(text) FROM public, anon;

GRANT EXECUTE ON FUNCTION public.delete_push_subscription(text) TO authenticated;

-- Unread model: one parameterized helper shared by the RPC, trigger and badge.
CREATE OR REPLACE FUNCTION public._unread_thread_count_for(p_user uuid)
  RETURNS integer
  LANGUAGE sql
  SECURITY DEFINER
  SET search_path = public, extensions, pg_temp
  AS $$
  SELECT
    count(*)::int
  FROM
    public.threads t
  WHERE(t.participant_a = p_user
    OR t.participant_b = p_user)
  AND EXISTS(
    SELECT
      1
    FROM
      public.messages m
    WHERE
      m.thread_id = t.id
      AND m.sender_id <> p_user
      AND m.created_at > COALESCE((
        SELECT
          r.last_read_at
        FROM public.thread_reads r
        WHERE
          r.thread_id = t.id
          AND r.user_id = p_user), 'epoch'::timestamptz));
$$;

REVOKE ALL ON FUNCTION public._unread_thread_count_for(uuid) FROM public, anon, authenticated;

CREATE OR REPLACE FUNCTION public.count_unread_threads()
  RETURNS integer
  LANGUAGE sql
  SECURITY DEFINER
  SET search_path = public, extensions, pg_temp
  AS $$
  SELECT
    public._unread_thread_count_for(auth.uid());
$$;

-- Fire-and-forget push dispatch on every new chat message. Any failure is
-- caught so the message insert always commits.
CREATE OR REPLACE FUNCTION public.tg_notify_message_push()
  RETURNS TRIGGER
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path = public, extensions, pg_temp
  AS $$
DECLARE
  v_thread public.threads;
  v_recipient uuid;
  v_url text;
  v_secret text;
  v_subs jsonb;
  v_handle text;
  v_payload jsonb;
BEGIN
  BEGIN
    SELECT
      *
    INTO
      v_thread
    FROM
      public.threads
    WHERE
      id = NEW.thread_id;
    IF NOT FOUND THEN
      RETURN NEW;
    END IF;

    IF NEW.sender_id = v_thread.participant_a THEN
      v_recipient := v_thread.participant_b;
    ELSIF NEW.sender_id = v_thread.participant_b THEN
      v_recipient := v_thread.participant_a;
    ELSE
      RETURN NEW;
    END IF;

    IF EXISTS (
      SELECT
        1
      FROM
        public.blocks b
      WHERE (b.blocker_id = NEW.sender_id
        AND b.blocked_id = v_recipient)
      OR (b.blocker_id = v_recipient
        AND b.blocked_id = NEW.sender_id)) THEN
  RETURN NEW;
  END IF;

  SELECT
    jsonb_agg(jsonb_build_object('endpoint', s.endpoint, 'keys', jsonb_build_object('p256dh', s.p256dh, 'auth', s.auth))
    ORDER BY s.created_at, s.endpoint)
  INTO
    v_subs
  FROM
    public.push_subscriptions s
  WHERE
    s.user_id = v_recipient
    AND s.last_seen > now() - INTERVAL '30 days';

  IF v_subs IS NULL THEN
    RETURN NEW;
  END IF;

  SELECT
    decrypted_secret
  INTO
    v_url
  FROM
    vault.decrypted_secrets
  WHERE
    name = 'push_dispatch_url'
  LIMIT 1;

  SELECT
    decrypted_secret
  INTO
    v_secret
  FROM
    vault.decrypted_secrets
  WHERE
    name = 'push_dispatch_secret'
  LIMIT 1;

  IF COALESCE(v_url, '') = '' OR COALESCE(v_secret, '') = '' THEN
    RETURN NEW;
  END IF;

  SELECT
    COALESCE(NULLIF(btrim(p.handle), ''), 'someone')
  INTO
    v_handle
  FROM
    public.profiles p
  WHERE
    p.id = NEW.sender_id;

  v_handle := COALESCE(v_handle, 'someone');

  v_payload := jsonb_build_object('thread_id', NEW.thread_id, 'sender_handle',
    LEFT (v_handle, 80), 'body',
    LEFT (btrim(NEW.body), 140), 'unread_count', public._unread_thread_count_for(v_recipient), 'subscriptions', v_subs);

  PERFORM
    net.http_post(url := v_url, body := v_payload, headers := jsonb_build_object('Content-Type', 'application/json', 'x-push-secret', v_secret), timeout_milliseconds := 5000);
  EXCEPTION
    WHEN OTHERS THEN
      RAISE WARNING 'push_dispatch_enqueue_failed sqlstate=%', SQLSTATE;
  END;

  RETURN NEW;
END
$$;

DROP TRIGGER IF EXISTS messages_notify_push ON public.messages;

CREATE TRIGGER messages_notify_push
  AFTER INSERT ON public.messages
  FOR EACH ROW
  EXECUTE FUNCTION public.tg_notify_message_push();

REVOKE ALL ON FUNCTION public.tg_notify_message_push() FROM public, anon, authenticated;

-- Age out devices that have not re-saved their subscription in 30 days.
CREATE OR REPLACE FUNCTION public.prune_push_subscriptions()
  RETURNS void
  LANGUAGE sql
  SECURITY DEFINER
  SET search_path = public, extensions, pg_temp
  AS $$
  DELETE FROM public.push_subscriptions
  WHERE last_seen < now() - INTERVAL '30 days';
$$;

REVOKE ALL ON FUNCTION public.prune_push_subscriptions() FROM public, anon, authenticated;

DO $$
BEGIN
  PERFORM
    cron.schedule('plateia_prune_push_subscriptions', '17 3 * * *', 'select public.prune_push_subscriptions();');
EXCEPTION
  WHEN OTHERS THEN
    RAISE NOTICE 'cron scheduling skipped: %', SQLERRM;
END
$$;
