-- 0017_moderation_emails.sql — moderation email outbox, opt-in action emails, warning, and filters.
CREATE TABLE IF NOT EXISTS public.moderation_emails(
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  cycle_id uuid NOT NULL,
  moderation_action_id uuid NOT NULL,
  recipient_user_id uuid NOT NULL,
  kind text NOT NULL CHECK (kind IN ('warning', 'author_action', 'reporter_outcome')),
  template_key text NOT NULL CHECK (template_key IN ('account_suspended', 'account_banned', 'post_hidden', 'message_hidden', 'cycle_dismissed', 'cycle_actioned', 'user_warning')),
  subject text,
  text_body text,
  status text NOT NULL DEFAULT 'queued' CHECK (status IN ('queued', 'sending', 'accepted', 'failed', 'cancelled')),
  attempts integer NOT NULL DEFAULT 0 CHECK (attempts >= 0),
  last_error text,
  idempotency_key text NOT NULL UNIQUE DEFAULT gen_random_uuid()::text,
  provider_message_id text,
  sending_at timestamptz,
  last_attempt_at timestamptz,
  accepted_at timestamptz,
  queued_at timestamptz NOT NULL DEFAULT now(),
  created_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE (moderation_action_id, recipient_user_id)
);

CREATE UNIQUE INDEX IF NOT EXISTS moderation_emails_one_warning_per_cycle ON public.moderation_emails(cycle_id)
WHERE
  kind = 'warning';

CREATE INDEX IF NOT EXISTS moderation_emails_cycle_idx ON public.moderation_emails(cycle_id, created_at, id);

CREATE INDEX IF NOT EXISTS moderation_emails_action_idx ON public.moderation_emails(moderation_action_id);

CREATE INDEX IF NOT EXISTS moderation_emails_recipient_idx ON public.moderation_emails(recipient_user_id);

CREATE INDEX IF NOT EXISTS moderation_emails_dispatch_idx ON public.moderation_emails(status, sending_at, queued_at, id);

ALTER TABLE public.moderation_emails ENABLE ROW LEVEL SECURITY;

REVOKE ALL ON TABLE public.moderation_emails FROM public, anon, authenticated;

ALTER TABLE public.moderation_actions
  DROP CONSTRAINT IF EXISTS moderation_actions_action_type_check;

ALTER TABLE public.moderation_actions
  ADD CONSTRAINT moderation_actions_action_type_check CHECK (action_type IN ('resolve_cycle', 'hide_post', 'restore_post', 'hide_message', 'restore_message', 'suspend_user', 'lift_suspension', 'ban_user', 'unban_user', 'warn_user'));

ALTER TABLE public.moderation_actions
  DROP CONSTRAINT IF EXISTS moderation_actions_shape;

ALTER TABLE public.moderation_actions
  ADD CONSTRAINT moderation_actions_shape CHECK ((action_type = 'resolve_cycle' AND cycle_id IS NOT NULL AND resolution IS NOT NULL AND target_user_id IS NULL) OR (action_type IN ('hide_post', 'restore_post') AND post_id IS NOT NULL AND cycle_id IS NULL AND message_id IS NULL AND resolution IS NULL AND target_user_id IS NULL) OR (action_type IN ('hide_message', 'restore_message') AND message_id IS NOT NULL AND post_id IS NULL AND cycle_id IS NULL AND resolution IS NULL AND target_user_id IS NULL) OR (action_type IN ('suspend_user', 'lift_suspension', 'ban_user', 'unban_user') AND target_user_id IS NOT NULL AND post_id IS NULL AND message_id IS NULL AND cycle_id IS NULL AND resolution IS NULL) OR (action_type = 'warn_user' AND cycle_id IS NOT NULL AND target_user_id IS NOT NULL AND post_id IS NULL AND message_id IS NULL AND resolution IS NULL));

CREATE UNIQUE INDEX IF NOT EXISTS moderation_actions_one_warn_per_cycle ON public.moderation_actions(cycle_id)
WHERE
  action_type = 'warn_user';

CREATE OR REPLACE FUNCTION public._moderation_email_cycle(p_post_id uuid DEFAULT NULL, p_message_id uuid DEFAULT NULL, p_user_id uuid DEFAULT NULL)
  RETURNS uuid
  LANGUAGE sql
  STABLE
  SECURITY DEFINER
  SET search_path = public, extensions, pg_temp
  AS $$
  SELECT
    rc.id
  FROM
    public.report_cycles rc
  LEFT JOIN public.posts p ON p.id = rc.post_id
  LEFT JOIN public.messages m ON m.id = rc.message_id
WHERE(p_post_id IS NOT NULL
  AND rc.post_id = p_post_id)
  OR(p_message_id IS NOT NULL
    AND rc.message_id = p_message_id)
  OR(p_user_id IS NOT NULL
    AND(p.author_id = p_user_id
      OR m.sender_id = p_user_id))
ORDER BY
(rc.closed_at IS NULL) DESC,
  rc.opened_at DESC,
  rc.id DESC
LIMIT 1;
$$;

REVOKE ALL ON FUNCTION public._moderation_email_cycle(uuid, uuid, uuid) FROM public, anon, authenticated;

CREATE OR REPLACE FUNCTION public._insert_moderation_email(p_cycle_id uuid, p_moderation_action_id uuid, p_recipient_user_id uuid, p_kind text, p_template_key text, p_target_excerpt text DEFAULT NULL, p_suspended_until timestamptz DEFAULT NULL)
  RETURNS uuid
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path = public, extensions, pg_temp
  AS $$
DECLARE
  v_target_kind text;
  v_excerpt text :=
  LEFT (COALESCE(p_target_excerpt, ''),
    200);
  v_until_text text;
  v_subject text;
  v_body text;
  v_id uuid;
BEGIN
  SELECT
    CASE WHEN rc.post_id IS NOT NULL THEN
      'post'
    ELSE
      'message'
    END
  INTO
    v_target_kind
  FROM
    public.report_cycles rc
  WHERE
    rc.id = p_cycle_id;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'report_cycle_unavailable'
      USING ERRCODE = 'P0001';
  END IF;
  CASE p_template_key
  WHEN 'account_suspended' THEN
    IF p_suspended_until IS NULL THEN
      RAISE EXCEPTION 'invalid_email_content'
        USING ERRCODE = '22023';
      END IF;
  v_until_text := to_char(p_suspended_until AT TIME ZONE 'UTC', 'YYYY-MM-DD HH24:MI:SS "UTC"');
  v_subject := 'Your Plateia account has been suspended';
  v_body := format('Your Plateia account has been suspended until %s. During this time you cannot use the app.', v_until_text);
  WHEN 'account_banned' THEN
    v_subject := 'Your Plateia account has been banned';
  v_body := 'Your Plateia account has been banned indefinitely. You cannot use the app while the ban is in place.';
  WHEN 'post_hidden' THEN
    v_subject := 'Your Plateia post was removed';
  v_body := format(E'A post you shared was removed for violating our community rules.\n\nRemoved post excerpt: "%s"', v_excerpt);
  WHEN 'message_hidden' THEN
    v_subject := 'Your Plateia message was removed';
  v_body := format(E'A message you sent was removed for violating our community rules.\n\nRemoved message excerpt: "%s"', v_excerpt);
  WHEN 'cycle_dismissed' THEN
    v_subject := 'Update on your Plateia report';
  v_body := format('Thanks for reporting a %s on Plateia. We reviewed the report and dismissed it without taking enforcement action.', v_target_kind);
  WHEN 'cycle_actioned' THEN
    v_subject := 'Update on your Plateia report';
  v_body := format('Thanks for reporting a %s on Plateia. We reviewed the report and took action.', v_target_kind);
  WHEN 'user_warning' THEN
    v_subject := 'Community rules warning from Plateia';
  v_body := format(E'A moderator reviewed a %s you shared and found it may violate our community rules. Please review the community rules and avoid similar content in the future.\n\nContent excerpt: "%s"', v_target_kind, v_excerpt);
ELSE
  RAISE EXCEPTION 'invalid_email_template'
    USING ERRCODE = '22023';
  END CASE;
  INSERT INTO public.moderation_emails(cycle_id, moderation_action_id, recipient_user_id, kind, template_key, subject, text_body)
    VALUES (p_cycle_id, p_moderation_action_id, p_recipient_user_id, p_kind, p_template_key, v_subject, v_body)
  RETURNING
    id
  INTO
    v_id;
  RETURN v_id;
END
$$;

REVOKE ALL ON FUNCTION public._insert_moderation_email(uuid, uuid, uuid, text, text, text, timestamptz) FROM public, anon, authenticated;

CREATE OR REPLACE FUNCTION public._cancel_moderation_email(p_email_id uuid, p_reason text)
  RETURNS void
  LANGUAGE sql
  SECURITY DEFINER
  SET search_path = public, extensions, pg_temp
  AS $$
  UPDATE
    public.moderation_emails
  SET
    status = 'cancelled',
    last_error =
  LEFT(COALESCE(NULLIF(btrim(p_reason), ''), 'cancelled'),
    500),
  subject = NULL,
  text_body = NULL,
  sending_at = NULL
WHERE
  id = p_email_id
  AND status IN('queued', 'sending', 'failed');
$$;

REVOKE ALL ON FUNCTION public._cancel_moderation_email(uuid, text) FROM public, anon, authenticated;

CREATE OR REPLACE FUNCTION public._scrub_moderation_emails_for_cycle(p_cycle_id uuid, p_reason text)
  RETURNS void
  LANGUAGE sql
  SECURITY DEFINER
  SET search_path = public, extensions, pg_temp
  AS $$
  UPDATE
    public.moderation_emails
  SET
    status = CASE WHEN status IN('queued', 'sending', 'failed') THEN
      'cancelled'
    ELSE
      status
    END,
    last_error = CASE WHEN status IN('queued', 'sending', 'failed') THEN
      LEFT(COALESCE(NULLIF(btrim(p_reason), ''), 'cancelled'),
        500)
    ELSE
      last_error
    END,
    subject = NULL,
    text_body = NULL,
    sending_at = CASE WHEN status IN('queued', 'sending', 'failed') THEN
      NULL
    ELSE
      sending_at
    END
  WHERE
    cycle_id = p_cycle_id
    AND(status IN('queued', 'sending', 'failed')
      OR subject IS NOT NULL
      OR text_body IS NOT NULL);
$$;

REVOKE ALL ON FUNCTION public._scrub_moderation_emails_for_cycle(uuid, text) FROM public, anon, authenticated;

CREATE OR REPLACE FUNCTION public.tg_moderation_emails_recipient_delete()
  RETURNS TRIGGER
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path = public, extensions, pg_temp
  AS $$
BEGIN
  UPDATE
    public.moderation_emails
  SET
    status = CASE WHEN status IN('queued', 'sending', 'failed') THEN
      'cancelled'
    ELSE
      status
    END,
    last_error = CASE WHEN status IN('queued', 'sending', 'failed') THEN
      'recipient_deleted'
    ELSE
      last_error
    END,
    subject = NULL,
    text_body = NULL,
    sending_at = CASE WHEN status IN('queued', 'sending', 'failed') THEN
      NULL
    ELSE
      sending_at
    END
  WHERE
    recipient_user_id = OLD.id
    AND(status IN('queued', 'sending', 'failed')
      OR subject IS NOT NULL
      OR text_body IS NOT NULL);
  RETURN OLD;
END
$$;

REVOKE ALL ON FUNCTION public.tg_moderation_emails_recipient_delete() FROM public, anon, authenticated;

DROP TRIGGER IF EXISTS moderation_emails_recipient_delete ON auth.users;

CREATE TRIGGER moderation_emails_recipient_delete
  BEFORE DELETE ON auth.users
  FOR EACH ROW
  EXECUTE FUNCTION public.tg_moderation_emails_recipient_delete();

CREATE OR REPLACE FUNCTION public.tg_moderation_emails_cycle_delete()
  RETURNS TRIGGER
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path = public, extensions, pg_temp
  AS $$
BEGIN
  PERFORM
    public._scrub_moderation_emails_for_cycle(OLD.id, 'cycle_deleted');
  RETURN OLD;
END
$$;

REVOKE ALL ON FUNCTION public.tg_moderation_emails_cycle_delete() FROM public, anon, authenticated;

DROP TRIGGER IF EXISTS moderation_emails_cycle_delete ON public.report_cycles;

CREATE TRIGGER moderation_emails_cycle_delete
  BEFORE DELETE ON public.report_cycles
  FOR EACH ROW
  EXECUTE FUNCTION public.tg_moderation_emails_cycle_delete();

-- Replace moderation action RPCs with optional email flags. Drop old overloads first.
DROP FUNCTION IF EXISTS public.moderator_resolve_report_cycle(uuid, text);

CREATE OR REPLACE FUNCTION public.moderator_resolve_report_cycle(p_cycle_id uuid, p_outcome text, p_email_reporters boolean DEFAULT FALSE)
  RETURNS void
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path = public, extensions, pg_temp
  AS $$
DECLARE
  v_uid uuid := auth.uid();
  v_post_id uuid;
  v_message_id uuid;
  v_locked uuid;
  v_cycle public.report_cycles;
  v_action_id uuid;
  v_reporter uuid;
  v_template text;
BEGIN
  PERFORM
    public._assert_account_active();
  IF v_uid IS NULL THEN
    RAISE EXCEPTION 'not_authenticated'
      USING ERRCODE = '28000';
  END IF;
  IF NOT EXISTS (
    SELECT
      1
    FROM
      public.moderation_allowlist ma
    WHERE
      ma.user_id = v_uid) THEN
  RAISE EXCEPTION 'moderator_access_denied'
    USING ERRCODE = 'P0001';
END IF;
  IF p_outcome IS NULL OR p_outcome NOT IN ('dismissed', 'actioned') THEN
    RAISE EXCEPTION 'invalid_resolution'
      USING ERRCODE = '22023';
  END IF;
  SELECT
    rc.post_id,
    rc.message_id
  INTO
    v_post_id,
    v_message_id
  FROM
    public.report_cycles rc
  WHERE
    rc.id = p_cycle_id;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'report_cycle_unavailable'
      USING ERRCODE = 'P0001';
  END IF;
  IF v_post_id IS NOT NULL THEN
    SELECT
      p.id
    INTO
      v_locked
    FROM
      public.posts p
    WHERE
      p.id = v_post_id
    FOR UPDATE;
    IF NOT FOUND THEN
      RAISE EXCEPTION 'report_cycle_unavailable'
        USING ERRCODE = 'P0001';
    END IF;
  ELSE
    SELECT
      m.id
    INTO
      v_locked
    FROM
      public.messages m
    WHERE
      m.id = v_message_id
    FOR UPDATE;
    IF NOT FOUND THEN
      RAISE EXCEPTION 'report_cycle_unavailable'
        USING ERRCODE = 'P0001';
    END IF;
  END IF;
  SELECT
    *
  INTO
    v_cycle
  FROM
    public.report_cycles rc
  WHERE
    rc.id = p_cycle_id
  FOR UPDATE;
  IF NOT FOUND OR v_cycle.post_id IS DISTINCT FROM v_post_id OR v_cycle.message_id IS DISTINCT FROM v_message_id THEN
    RAISE EXCEPTION 'report_cycle_unavailable'
      USING ERRCODE = 'P0001';
  END IF;
  IF v_cycle.closed_at IS NOT NULL THEN
    RAISE EXCEPTION 'report_cycle_already_resolved'
      USING ERRCODE = 'P0001';
  END IF;
  UPDATE
    public.report_cycles
  SET
    closed_at = now(),
    resolution = p_outcome,
    resolved_by = v_uid
  WHERE
    id = p_cycle_id
    AND closed_at IS NULL;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'report_cycle_already_resolved'
      USING ERRCODE = 'P0001';
  END IF;
INSERT INTO public.moderation_actions(action_type, actor_id, cycle_id, post_id, resolution, resulting_state)
  VALUES ('resolve_cycle', v_uid, p_cycle_id, v_post_id, p_outcome, jsonb_build_object('status', 'closed', 'resolution', p_outcome))
RETURNING
  id
INTO
  v_action_id;
  IF COALESCE(p_email_reporters, FALSE) THEN
    v_template := CASE p_outcome
    WHEN 'dismissed' THEN
      'cycle_dismissed'
    ELSE
      'cycle_actioned'
    END;
    FOR v_reporter IN SELECT DISTINCT
      r.reporter_id
    FROM
      public.reports r
    WHERE
      r.cycle_id = p_cycle_id
    ORDER BY
      r.reporter_id LOOP
        PERFORM
          public._insert_moderation_email(p_cycle_id, v_action_id, v_reporter, 'reporter_outcome', v_template);
      END LOOP;
  END IF;
END
$$;

REVOKE ALL ON FUNCTION public.moderator_resolve_report_cycle(uuid, text, boolean) FROM public, anon;

GRANT EXECUTE ON FUNCTION public.moderator_resolve_report_cycle(uuid, text, boolean) TO authenticated;

DROP FUNCTION IF EXISTS public.moderator_set_post_hidden(uuid, boolean);

CREATE OR REPLACE FUNCTION public.moderator_set_post_hidden(p_post_id uuid, p_hidden boolean, p_email_author boolean DEFAULT FALSE)
  RETURNS void
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path = public, extensions, pg_temp
  AS $$
DECLARE
  v_uid uuid := auth.uid();
  v_author uuid;
  v_text text;
  v_is_hidden boolean;
  v_action_id uuid;
  v_cycle_id uuid;
BEGIN
  PERFORM
    public._assert_account_active();
  IF v_uid IS NULL THEN
    RAISE EXCEPTION 'not_authenticated'
      USING ERRCODE = '28000';
  END IF;
  IF NOT EXISTS (
    SELECT
      1
    FROM
      public.moderation_allowlist ma
    WHERE
      ma.user_id = v_uid) THEN
  RAISE EXCEPTION 'moderator_access_denied'
    USING ERRCODE = 'P0001';
END IF;
  IF p_hidden IS NULL THEN
    RAISE EXCEPTION 'invalid_hidden_state'
      USING ERRCODE = '22023';
  END IF;
  SELECT
    p.author_id,
    p.text
  INTO
    v_author,
    v_text
  FROM
    public.posts p
  WHERE
    p.id = p_post_id
  FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'post_unavailable'
      USING ERRCODE = 'P0001';
  END IF;
  IF NOT EXISTS (
    SELECT
      1
    FROM
      public.report_cycles rc
    WHERE
      rc.post_id = p_post_id) THEN
  RAISE EXCEPTION 'post_not_report_linked'
  USING ERRCODE = 'P0001';
END IF;
  PERFORM
    1
  FROM
    public.post_moderation_state pms
  WHERE
    pms.post_id = p_post_id
  FOR UPDATE;
  v_is_hidden := FOUND;
  IF p_hidden THEN
    IF v_is_hidden THEN
      RAISE EXCEPTION 'post_already_hidden'
        USING ERRCODE = 'P0001';
    END IF;
    INSERT INTO public.post_moderation_state(post_id, hidden_at, hidden_by)
      VALUES (p_post_id, now(), v_uid);
    INSERT INTO public.moderation_actions(action_type, actor_id, cycle_id, post_id, resolution, resulting_state)
      VALUES ('hide_post', v_uid, NULL, p_post_id, NULL, jsonb_build_object('moderation_hidden', TRUE))
    RETURNING
      id
    INTO
      v_action_id;
    IF COALESCE(p_email_author, FALSE) THEN
      v_cycle_id := public._moderation_email_cycle(p_post_id => p_post_id);
      IF v_cycle_id IS NULL THEN
        RAISE EXCEPTION 'report_cycle_unavailable'
          USING ERRCODE = 'P0001';
      END IF;
      PERFORM
        public._insert_moderation_email(v_cycle_id, v_action_id, v_author, 'author_action', 'post_hidden', v_text);
    END IF;
  ELSE
    IF NOT v_is_hidden THEN
      RAISE EXCEPTION 'post_not_hidden'
        USING ERRCODE = 'P0001';
    END IF;
    DELETE FROM public.post_moderation_state
    WHERE post_id = p_post_id;
    INSERT INTO public.moderation_actions(action_type, actor_id, cycle_id, post_id, resolution, resulting_state)
      VALUES ('restore_post', v_uid, NULL, p_post_id, NULL, jsonb_build_object('moderation_hidden', FALSE));
  END IF;
END
$$;

REVOKE ALL ON FUNCTION public.moderator_set_post_hidden(uuid, boolean, boolean) FROM public, anon;

GRANT EXECUTE ON FUNCTION public.moderator_set_post_hidden(uuid, boolean, boolean) TO authenticated;

DROP FUNCTION IF EXISTS public.moderator_set_message_hidden(uuid, boolean);

CREATE OR REPLACE FUNCTION public.moderator_set_message_hidden(p_message_id uuid, p_hidden boolean, p_email_sender boolean DEFAULT FALSE)
  RETURNS void
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path = public, extensions, pg_temp
  AS $$
DECLARE
  v_uid uuid := auth.uid();
  v_sender uuid;
  v_body text;
  v_is_hidden boolean;
  v_action_id uuid;
  v_cycle_id uuid;
BEGIN
  PERFORM
    public._assert_account_active();
  IF v_uid IS NULL THEN
    RAISE EXCEPTION 'not_authenticated'
      USING ERRCODE = '28000';
  END IF;
  IF NOT EXISTS (
    SELECT
      1
    FROM
      public.moderation_allowlist ma
    WHERE
      ma.user_id = v_uid) THEN
  RAISE EXCEPTION 'moderator_access_denied'
    USING ERRCODE = 'P0001';
END IF;
  IF p_hidden IS NULL THEN
    RAISE EXCEPTION 'invalid_hidden_state'
      USING ERRCODE = '22023';
  END IF;
  SELECT
    m.sender_id,
    m.body
  INTO
    v_sender,
    v_body
  FROM
    public.messages m
  WHERE
    m.id = p_message_id
  FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'message_unavailable'
      USING ERRCODE = 'P0001';
  END IF;
  IF NOT EXISTS (
    SELECT
      1
    FROM
      public.report_cycles rc
    WHERE
      rc.message_id = p_message_id) THEN
  RAISE EXCEPTION 'message_not_report_linked'
  USING ERRCODE = 'P0001';
END IF;
  PERFORM
    1
  FROM
    public.message_moderation_state mms
  WHERE
    mms.message_id = p_message_id
  FOR UPDATE;
  v_is_hidden := FOUND;
  IF p_hidden THEN
    IF v_is_hidden THEN
      RAISE EXCEPTION 'message_already_hidden'
        USING ERRCODE = 'P0001';
    END IF;
    INSERT INTO public.message_moderation_state(message_id, hidden_at, hidden_by)
      VALUES (p_message_id, now(), v_uid);
    INSERT INTO public.moderation_actions(action_type, actor_id, cycle_id, post_id, message_id, resolution, resulting_state)
      VALUES ('hide_message', v_uid, NULL, NULL, p_message_id, NULL, jsonb_build_object('moderation_hidden', TRUE))
    RETURNING
      id
    INTO
      v_action_id;
    IF COALESCE(p_email_sender, FALSE) THEN
      v_cycle_id := public._moderation_email_cycle(p_message_id => p_message_id);
      IF v_cycle_id IS NULL THEN
        RAISE EXCEPTION 'report_cycle_unavailable'
          USING ERRCODE = 'P0001';
      END IF;
      PERFORM
        public._insert_moderation_email(v_cycle_id, v_action_id, v_sender, 'author_action', 'message_hidden', v_body);
    END IF;
  ELSE
    IF NOT v_is_hidden THEN
      RAISE EXCEPTION 'message_not_hidden'
        USING ERRCODE = 'P0001';
    END IF;
    DELETE FROM public.message_moderation_state
    WHERE message_id = p_message_id;
    INSERT INTO public.moderation_actions(action_type, actor_id, cycle_id, post_id, message_id, resolution, resulting_state)
      VALUES ('restore_message', v_uid, NULL, NULL, p_message_id, NULL, jsonb_build_object('moderation_hidden', FALSE));
  END IF;
END
$$;

REVOKE ALL ON FUNCTION public.moderator_set_message_hidden(uuid, boolean, boolean) FROM public, anon;

GRANT EXECUTE ON FUNCTION public.moderator_set_message_hidden(uuid, boolean, boolean) TO authenticated;

DROP FUNCTION IF EXISTS public.moderator_suspend_user(uuid, integer);

CREATE OR REPLACE FUNCTION public.moderator_suspend_user(p_user_id uuid, p_days integer, p_email_user boolean DEFAULT FALSE)
  RETURNS void
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path = public, extensions, pg_temp
  AS $$
DECLARE
  v_uid uuid := auth.uid();
  v_standing text;
  v_old_until timestamptz;
  v_until timestamptz;
  v_action_id uuid;
  v_cycle_id uuid;
BEGIN
  SELECT
    current_standing,
    current_suspended_until
  INTO
    v_standing,
    v_old_until
  FROM
    public._moderator_begin_account_action(p_user_id);
  IF p_days IS NULL OR p_days < 1 OR p_days > 30 THEN
    RAISE EXCEPTION 'invalid_suspension_days'
      USING ERRCODE = '22023';
  END IF;
  IF v_standing = 'banned' THEN
    RAISE EXCEPTION 'user_is_banned'
      USING ERRCODE = 'P0001';
  END IF;
  v_until := now() + make_interval(days => p_days);
  INSERT INTO public.account_restrictions(user_id, kind, suspended_until, updated_by, updated_at)
    VALUES (p_user_id, 'suspended', v_until, v_uid, now())
  ON CONFLICT (user_id)
    DO UPDATE SET
      kind = EXCLUDED.kind,
      suspended_until = EXCLUDED.suspended_until,
      updated_by = EXCLUDED.updated_by,
      updated_at = now();
  INSERT INTO public.moderation_actions(action_type, actor_id, target_user_id, resulting_state)
    VALUES ('suspend_user', v_uid, p_user_id, jsonb_build_object('standing', 'suspended', 'suspended_until', v_until))
  RETURNING
    id
  INTO
    v_action_id;
  IF COALESCE(p_email_user, FALSE) THEN
    v_cycle_id := public._moderation_email_cycle(p_user_id => p_user_id);
    IF v_cycle_id IS NULL THEN
      RAISE EXCEPTION 'report_cycle_unavailable'
        USING ERRCODE = 'P0001';
    END IF;
    PERFORM
      public._insert_moderation_email(v_cycle_id, v_action_id, p_user_id, 'author_action', 'account_suspended', NULL, v_until);
  END IF;
END
$$;

REVOKE ALL ON FUNCTION public.moderator_suspend_user(uuid, integer, boolean) FROM public, anon;

GRANT EXECUTE ON FUNCTION public.moderator_suspend_user(uuid, integer, boolean) TO authenticated;

DROP FUNCTION IF EXISTS public.moderator_ban_user(uuid);

CREATE OR REPLACE FUNCTION public.moderator_ban_user(p_user_id uuid, p_email_user boolean DEFAULT FALSE)
  RETURNS void
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path = public, extensions, pg_temp
  AS $$
DECLARE
  v_uid uuid := auth.uid();
  v_standing text;
  v_old_until timestamptz;
  v_action_id uuid;
  v_cycle_id uuid;
BEGIN
  SELECT
    current_standing,
    current_suspended_until
  INTO
    v_standing,
    v_old_until
  FROM
    public._moderator_begin_account_action(p_user_id);
  IF v_standing = 'banned' THEN
    RAISE EXCEPTION 'user_already_banned'
      USING ERRCODE = 'P0001';
  END IF;
  INSERT INTO public.account_restrictions(user_id, kind, suspended_until, updated_by, updated_at)
    VALUES (p_user_id, 'banned', NULL, v_uid, now())
  ON CONFLICT (user_id)
    DO UPDATE SET
      kind = EXCLUDED.kind,
      suspended_until = NULL,
      updated_by = EXCLUDED.updated_by,
      updated_at = now();
  INSERT INTO public.moderation_actions(action_type, actor_id, target_user_id, resulting_state)
    VALUES ('ban_user', v_uid, p_user_id, jsonb_build_object('standing', 'banned'))
  RETURNING
    id
  INTO
    v_action_id;
  IF COALESCE(p_email_user, FALSE) THEN
    v_cycle_id := public._moderation_email_cycle(p_user_id => p_user_id);
    IF v_cycle_id IS NULL THEN
      RAISE EXCEPTION 'report_cycle_unavailable'
        USING ERRCODE = 'P0001';
    END IF;
    PERFORM
      public._insert_moderation_email(v_cycle_id, v_action_id, p_user_id, 'author_action', 'account_banned');
  END IF;
END
$$;

REVOKE ALL ON FUNCTION public.moderator_ban_user(uuid, boolean) FROM public, anon;

GRANT EXECUTE ON FUNCTION public.moderator_ban_user(uuid, boolean) TO authenticated;

CREATE OR REPLACE FUNCTION public.moderator_warn_user(p_cycle_id uuid)
  RETURNS void
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path = public, extensions, pg_temp
  AS $$
DECLARE
  v_uid uuid := auth.uid();
  v_post_id uuid;
  v_message_id uuid;
  v_cycle public.report_cycles;
  v_target_user uuid;
  v_target_text text;
  v_action_id uuid;
BEGIN
  PERFORM
    public._assert_account_active();
  IF v_uid IS NULL THEN
    RAISE EXCEPTION 'not_authenticated'
      USING ERRCODE = '28000';
  END IF;
  IF NOT EXISTS (
    SELECT
      1
    FROM
      public.moderation_allowlist ma
    WHERE
      ma.user_id = v_uid) THEN
  RAISE EXCEPTION 'moderator_access_denied'
    USING ERRCODE = 'P0001';
END IF;
  SELECT
    rc.post_id,
    rc.message_id
  INTO
    v_post_id,
    v_message_id
  FROM
    public.report_cycles rc
  WHERE
    rc.id = p_cycle_id;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'report_cycle_unavailable'
      USING ERRCODE = 'P0001';
  END IF;
  IF v_post_id IS NOT NULL THEN
    SELECT
      p.author_id,
      p.text
    INTO
      v_target_user,
      v_target_text
    FROM
      public.posts p
    WHERE
      p.id = v_post_id
    FOR UPDATE;
    IF NOT FOUND THEN
      RAISE EXCEPTION 'report_cycle_unavailable'
        USING ERRCODE = 'P0001';
    END IF;
  ELSE
    SELECT
      m.sender_id,
      m.body
    INTO
      v_target_user,
      v_target_text
    FROM
      public.messages m
    WHERE
      m.id = v_message_id
    FOR UPDATE;
    IF NOT FOUND THEN
      RAISE EXCEPTION 'report_cycle_unavailable'
        USING ERRCODE = 'P0001';
    END IF;
  END IF;
  SELECT
    *
  INTO
    v_cycle
  FROM
    public.report_cycles rc
  WHERE
    rc.id = p_cycle_id
  FOR UPDATE;
  IF NOT FOUND OR v_cycle.post_id IS DISTINCT FROM v_post_id OR v_cycle.message_id IS DISTINCT FROM v_message_id THEN
    RAISE EXCEPTION 'report_cycle_unavailable'
      USING ERRCODE = 'P0001';
  END IF;
  IF NOT EXISTS (
    SELECT
      1
    FROM
      public.reports r
    WHERE
      r.cycle_id = p_cycle_id)
  AND NOT EXISTS (
    SELECT
      1
    FROM
      public.moderation_emails me
    WHERE
      me.cycle_id = p_cycle_id) THEN
  RAISE EXCEPTION 'report_cycle_unavailable'
  USING ERRCODE = 'P0001';
END IF;
  IF EXISTS (
    SELECT
      1
    FROM
      public.moderation_actions ma
    WHERE
      ma.cycle_id = p_cycle_id
      AND ma.action_type = 'warn_user') THEN
  RAISE EXCEPTION 'warning_already_issued'
  USING ERRCODE = 'P0001';
END IF;
INSERT INTO public.moderation_actions(action_type, actor_id, cycle_id, target_user_id, resulting_state)
  VALUES ('warn_user', v_uid, p_cycle_id, v_target_user, jsonb_build_object('warning', 'requested'))
RETURNING
  id
INTO
  v_action_id;
  PERFORM
    public._insert_moderation_email(p_cycle_id, v_action_id, v_target_user, 'warning', 'user_warning', v_target_text);
END
$$;

REVOKE ALL ON FUNCTION public.moderator_warn_user(uuid) FROM public, anon;

GRANT EXECUTE ON FUNCTION public.moderator_warn_user(uuid) TO authenticated;

CREATE OR REPLACE FUNCTION public.moderator_retry_email(p_email_id uuid)
  RETURNS void
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path = public, extensions, pg_temp
  AS $$
DECLARE
  v_uid uuid := auth.uid();
  v_email public.moderation_emails;
BEGIN
  PERFORM
    public._assert_account_active();
  IF v_uid IS NULL THEN
    RAISE EXCEPTION 'not_authenticated'
      USING ERRCODE = '28000';
  END IF;
  IF NOT EXISTS (
    SELECT
      1
    FROM
      public.moderation_allowlist ma
    WHERE
      ma.user_id = v_uid) THEN
  RAISE EXCEPTION 'moderator_access_denied'
    USING ERRCODE = 'P0001';
END IF;
  IF p_email_id IS NULL THEN
    RAISE EXCEPTION 'email_unavailable'
      USING ERRCODE = 'P0001';
  END IF;
  SELECT
    *
  INTO
    v_email
  FROM
    public.moderation_emails me
  WHERE
    me.id = p_email_id
  FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'email_unavailable'
      USING ERRCODE = 'P0001';
  END IF;
  IF v_email.status <> 'failed' THEN
    RAISE EXCEPTION 'email_not_retryable'
      USING ERRCODE = 'P0001';
  END IF;
  IF NOT EXISTS (
    SELECT
      1
    FROM
      public.report_cycles rc
    WHERE
      rc.id = v_email.cycle_id) THEN
  PERFORM
    public._cancel_moderation_email(v_email.id, 'cycle_deleted');
  RETURN;
END IF;
  IF NOT EXISTS (
    SELECT
      1
    FROM
      auth.users u
    WHERE
      u.id = v_email.recipient_user_id) THEN
  PERFORM
    public._cancel_moderation_email(v_email.id, 'recipient_deleted');
  RETURN;
END IF;
  UPDATE
    public.moderation_emails
  SET
    status = 'queued',
    last_error = NULL,
    sending_at = NULL
  WHERE
    id = p_email_id;
END
$$;

REVOKE ALL ON FUNCTION public.moderator_retry_email(uuid) FROM public, anon;

GRANT EXECUTE ON FUNCTION public.moderator_retry_email(uuid) TO authenticated;

-- Service-role-only worker RPCs -------------------------------------------------
CREATE OR REPLACE FUNCTION public.claim_moderation_email_batch(p_limit integer DEFAULT 10)
  RETURNS TABLE(
    id uuid,
    cycle_id uuid,
    moderation_action_id uuid,
    recipient_user_id uuid,
    kind text,
    template_key text,
    subject text,
    text_body text,
    status text,
    attempts integer,
    idempotency_key text,
    recipient_email text,
    cycle_exists boolean,
    queued_at timestamptz,
    created_at timestamptz)
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path = public,
  extensions,
  pg_temp
  AS $$
DECLARE
  v_limit integer := GREATEST(1, LEAST(COALESCE(p_limit, 10), 50));
BEGIN
  UPDATE
    public.moderation_emails me
  SET
    status = 'failed',
    last_error = 'worker_lease_expired',
    sending_at = NULL
  WHERE
    me.status = 'sending'
    AND me.sending_at < now() - INTERVAL '5 minutes';
  RETURN QUERY WITH picked AS (
    SELECT
      me.id
    FROM
      public.moderation_emails me
    WHERE
      me.status = 'queued'
    ORDER BY
      me.queued_at ASC,
      me.id ASC
    FOR UPDATE
      SKIP LOCKED
    LIMIT v_limit
),
claimed AS (
  UPDATE
    public.moderation_emails me
  SET
    status = 'sending',
    sending_at = now(),
    last_attempt_at = now(),
    attempts = me.attempts + 1
  FROM
    picked p
  WHERE
    me.id = p.id
  RETURNING
    me.*
)
SELECT
  c.id,
  c.cycle_id,
  c.moderation_action_id,
  c.recipient_user_id,
  c.kind,
  c.template_key,
  c.subject,
  c.text_body,
  c.status,
  c.attempts,
  c.idempotency_key,
  u.email::text,
  EXISTS (
    SELECT
      1
    FROM
      public.report_cycles rc
    WHERE
      rc.id = c.cycle_id), c.queued_at, c.created_at
FROM
  claimed c
  LEFT JOIN auth.users u ON u.id = c.recipient_user_id
ORDER BY
  c.queued_at ASC,
  c.id ASC;
END
$$;

REVOKE ALL ON FUNCTION public.claim_moderation_email_batch(integer) FROM public, anon, authenticated;

GRANT EXECUTE ON FUNCTION public.claim_moderation_email_batch(integer) TO service_role;

CREATE OR REPLACE FUNCTION public.moderation_email_mark_accepted(p_email_id uuid, p_provider_message_id text)
  RETURNS void
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path = public, extensions, pg_temp
  AS $$
BEGIN
  IF p_email_id IS NULL OR p_provider_message_id IS NULL OR btrim(p_provider_message_id) = '' THEN
    RAISE EXCEPTION 'invalid_provider_message_id'
      USING ERRCODE = '22023';
  END IF;
  UPDATE
    public.moderation_emails me
  SET
    status = 'accepted',
    provider_message_id =
    LEFT(btrim(p_provider_message_id),
      500),
    accepted_at = now(),
    sending_at = NULL,
    last_error = NULL
  WHERE
    me.id = p_email_id
    AND me.status = 'sending';
  IF NOT FOUND THEN
    RAISE EXCEPTION 'email_not_sending'
      USING ERRCODE = 'P0001';
  END IF;
END
$$;

REVOKE ALL ON FUNCTION public.moderation_email_mark_accepted(uuid, text) FROM public, anon, authenticated;

GRANT EXECUTE ON FUNCTION public.moderation_email_mark_accepted(uuid, text) TO service_role;

CREATE OR REPLACE FUNCTION public.moderation_email_mark_failed(p_email_id uuid, p_error text)
  RETURNS void
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path = public, extensions, pg_temp
  AS $$
BEGIN
  UPDATE
    public.moderation_emails me
  SET
    status = 'failed',
    last_error =
    LEFT(COALESCE(NULLIF(btrim(p_error), ''), 'dispatch_failed'),
      500),
    sending_at = NULL
  WHERE
    me.id = p_email_id
    AND me.status = 'sending';
  IF NOT FOUND THEN
    RAISE EXCEPTION 'email_not_sending'
      USING ERRCODE = 'P0001';
  END IF;
END
$$;

REVOKE ALL ON FUNCTION public.moderation_email_mark_failed(uuid, text) FROM public, anon, authenticated;

GRANT EXECUTE ON FUNCTION public.moderation_email_mark_failed(uuid, text) TO service_role;

CREATE OR REPLACE FUNCTION public.moderation_email_cancel(p_email_id uuid, p_reason text)
  RETURNS void
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path = public, extensions, pg_temp
  AS $$
BEGIN
  IF p_email_id IS NULL OR NOT EXISTS(
    SELECT
      1
    FROM
      public.moderation_emails me
    WHERE
      me.id = p_email_id) THEN
    RAISE EXCEPTION 'email_unavailable'
      USING ERRCODE = 'P0001';
  END IF;
  PERFORM
    public._cancel_moderation_email(p_email_id, p_reason);
END
$$;

REVOKE ALL ON FUNCTION public.moderation_email_cancel(uuid, text) FROM public, anon, authenticated;

GRANT EXECUTE ON FUNCTION public.moderation_email_cancel(uuid, text) TO service_role;

-- Read RPC with cycle/email filters and focused cycle lookup -------------------
DROP FUNCTION IF EXISTS public.get_moderation_report_cycles(integer, text);

CREATE OR REPLACE FUNCTION public.get_moderation_report_cycles(p_limit integer DEFAULT 20, p_cursor text DEFAULT NULL, p_cycle_status text DEFAULT 'open', p_email_status text DEFAULT 'any', p_cycle_id uuid DEFAULT NULL)
  RETURNS TABLE(
    row_cursor text,
    CYCLE jsonb)
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path = public,
  extensions,
  pg_temp
  AS $$
DECLARE
  v_uid uuid := auth.uid();
  v_limit integer := GREATEST(1, LEAST(COALESCE(p_limit, 20), 100));
  v_cycle_status text := COALESCE(p_cycle_status, 'open');
  v_email_status text := COALESCE(p_email_status, 'any');
  v_parts text[];
  v_cur_epoch numeric;
  v_cur_id uuid;
BEGIN
  PERFORM
    public._assert_account_active();
  IF v_uid IS NULL THEN
    RAISE EXCEPTION 'not_authenticated'
      USING ERRCODE = '28000';
  END IF;
  IF NOT EXISTS (
    SELECT
      1
    FROM
      public.moderation_allowlist ma
    WHERE
      ma.user_id = v_uid) THEN
  RAISE EXCEPTION 'moderator_access_denied'
    USING ERRCODE = 'P0001';
END IF;
  IF v_cycle_status NOT IN ('open', 'all', 'dismissed', 'actioned') THEN
    RAISE EXCEPTION 'invalid_cycle_filter'
      USING ERRCODE = '22023';
  END IF;
  IF v_email_status NOT IN ('any', 'attention', 'failed', 'accepted', 'none') THEN
    RAISE EXCEPTION 'invalid_email_filter'
      USING ERRCODE = '22023';
  END IF;
  IF p_cursor IS NOT NULL AND p_cursor <> '' THEN
    v_parts := string_to_array(p_cursor, '|');
    IF COALESCE(array_length(v_parts, 1), 0) <> 2 THEN
      RAISE EXCEPTION 'invalid_cursor'
        USING ERRCODE = '22023';
    END IF;
    BEGIN
      v_cur_epoch := v_parts[1]::numeric;
      v_cur_id := v_parts[2]::uuid;
    EXCEPTION
      WHEN OTHERS THEN
        RAISE EXCEPTION 'invalid_cursor' USING ERRCODE = '22023';
    END;
END IF;
RETURN QUERY WITH base_cycles AS (
  SELECT
    rc.id,
    rc.post_id,
    rc.message_id,
    rc.opened_at,
    rc.closed_at,
    rc.resolution,
(EXTRACT(EPOCH FROM rc.opened_at))::numeric AS opened_epoch
  FROM
    public.report_cycles rc
  WHERE (rc.closed_at IS NULL
    AND EXISTS (
      SELECT
        1
      FROM
        public.reports r
      WHERE
        r.cycle_id = rc.id)
      AND ((rc.post_id IS NOT NULL
          AND EXISTS (
            SELECT
              1
            FROM
              public.posts p
            WHERE
              p.id = rc.post_id))
          OR (rc.message_id IS NOT NULL
            AND EXISTS (
              SELECT
                1
              FROM
                public.messages m
              WHERE
                m.id = rc.message_id))))
        OR (rc.closed_at IS NOT NULL
          AND (EXISTS (
              SELECT
                1
              FROM
                public.reports r
              WHERE
                r.cycle_id = rc.id)
              OR EXISTS (
                SELECT
                  1
                FROM
                  public.moderation_emails me
                WHERE
                  me.cycle_id = rc.id)))
),
scoped AS (
  SELECT
    bc.*
  FROM
    base_cycles bc
  WHERE (p_cycle_id IS NOT NULL
    AND bc.id = p_cycle_id)
  OR (p_cycle_id IS NULL
    AND (p_cursor IS NULL
      OR p_cursor = ''
      OR (bc.opened_epoch,
        bc.id) >(v_cur_epoch,
        v_cur_id)))
),
cycle_filtered AS (
  SELECT
    s.*
  FROM
    scoped s
  WHERE
    p_cycle_id IS NOT NULL
    OR v_cycle_status = 'all'
    OR (v_cycle_status = 'open'
      AND s.closed_at IS NULL)
    OR (v_cycle_status = 'dismissed'
      AND s.closed_at IS NOT NULL
      AND s.resolution = 'dismissed')
    OR (v_cycle_status = 'actioned'
      AND s.closed_at IS NOT NULL
      AND s.resolution = 'actioned')
),
email_filtered AS (
  SELECT
    cf.*
  FROM
    cycle_filtered cf
  WHERE
    p_cycle_id IS NOT NULL
    OR v_email_status = 'any'
    OR (v_email_status = 'attention'
      AND EXISTS (
        SELECT
          1
        FROM
          public.moderation_emails me
        WHERE
          me.cycle_id = cf.id
          AND me.status IN ('queued', 'sending', 'failed')))
      OR (v_email_status = 'failed'
        AND EXISTS (
          SELECT
            1
          FROM
            public.moderation_emails me
          WHERE
            me.cycle_id = cf.id
            AND me.status = 'failed'))
        OR (v_email_status = 'accepted'
          AND EXISTS (
            SELECT
              1
            FROM
              public.moderation_emails me
            WHERE
              me.cycle_id = cf.id
              AND me.status = 'accepted'))
          OR (v_email_status = 'none'
            AND NOT EXISTS (
              SELECT
                1
              FROM
                public.moderation_emails me
              WHERE
                me.cycle_id = cf.id))
),
page_cycles AS (
  SELECT
    f.*,
(
      SELECT
        count(*)::int
      FROM
        public.reports r
      WHERE
        r.cycle_id = f.id) AS report_count,
      CASE WHEN f.post_id IS NOT NULL THEN
      (
        SELECT
          p.author_id
        FROM
          public.posts p
        WHERE
          p.id = f.post_id)
      ELSE
        (
          SELECT
            m.sender_id
          FROM
            public.messages m
          WHERE
            m.id = f.message_id)
      END AS target_user_id
    FROM
      email_filtered f
    ORDER BY
      f.opened_epoch ASC,
      f.id ASC
    LIMIT CASE WHEN p_cycle_id IS NOT NULL THEN
      1
    ELSE
      v_limit
    END
)
SELECT
  format('%s|%s', pc.opened_epoch, pc.id),
jsonb_build_object('cycle_id', pc.id, 'target_kind', CASE WHEN pc.post_id IS NOT NULL THEN
    'post'
  ELSE
    'message'
  END, 'target_id', COALESCE(pc.post_id, pc.message_id), 'target_user_id', pc.target_user_id, 'target_standing', public._account_standing_kind(pc.target_user_id), 'target_suspended_until',(
  SELECT
    ar.suspended_until
  FROM public.account_restrictions ar
WHERE
  ar.user_id = pc.target_user_id
  AND ar.kind = 'suspended'
  AND ar.suspended_until > now()), 'opened_at', pc.opened_at, 'closed_at', pc.closed_at, 'resolution', pc.resolution, 'report_count', pc.report_count, 'reports',(
  SELECT
    COALESCE(jsonb_agg(jsonb_build_object('reporter_handle', rp.handle, 'reason_code', r.reason_code, 'details', r.details, 'created_at', r.created_at)
    ORDER BY r.created_at ASC, r.id ASC), '[]'::jsonb)
FROM public.reports r
  LEFT JOIN public.profiles rp ON rp.id = r.reporter_id
WHERE
  r.cycle_id = pc.id), 'emails',(
  SELECT
    COALESCE(jsonb_agg(jsonb_build_object('id', me.id, 'kind', me.kind, 'recipient_handle', mp.handle, 'status', me.status, 'attempts', me.attempts, 'last_error', me.last_error, 'queued_at', me.queued_at, 'last_attempt_at', me.last_attempt_at, 'accepted_at', me.accepted_at, 'created_at', me.created_at)
      ORDER BY me.created_at ASC, me.id ASC), '[]'::jsonb)
FROM public.moderation_emails me
  LEFT JOIN public.profiles mp ON mp.id = me.recipient_user_id
WHERE
  me.cycle_id = pc.id), 'post', CASE WHEN pc.post_id IS NOT NULL THEN
(
  SELECT
    jsonb_build_object('id', p.id, 'text', p.text, 'author_handle', ap.handle, 'lang', p.lang, 'nsfw', p.nsfw, 'area_label', p.area_label, 'status', p.status::text, 'moderation_hidden', EXISTS (
        SELECT
          1
        FROM public.post_moderation_state pms
      WHERE
        pms.post_id = p.id), 'created_at', p.created_at)
FROM public.posts p
  LEFT JOIN public.profiles ap ON ap.id = p.author_id
WHERE
  p.id = pc.post_id)
ELSE
  NULL
END, 'message', CASE WHEN pc.message_id IS NOT NULL THEN
(
  SELECT
    jsonb_build_object('thread_id', tm.thread_id, 'moderation_hidden', EXISTS (
        SELECT
          1
        FROM public.message_moderation_state mms
      WHERE
        mms.message_id = tm.id), 'post_excerpt',(
        SELECT
          CASE WHEN lp.text IS NULL THEN
            NULL
          ELSE
            LEFT (lp.text, 200)
          END
        FROM public.threads th
      LEFT JOIN public.posts lp ON lp.id = th.post_id
    WHERE
      th.id = tm.thread_id), 'messages',(
      SELECT
        COALESCE(jsonb_agg(jsonb_build_object('id', mx.id, 'body', mx.body, 'sender_handle', mx.sender_handle, 'created_at', mx.created_at, 'is_reported', mx.id = tm.id, 'moderation_hidden', mx.moderation_hidden)
          ORDER BY mx.created_at ASC, mx.id ASC), '[]'::jsonb)
    FROM (
      SELECT
        e2.id, e2.body, e2.created_at, sp.handle AS sender_handle, EXISTS (
          SELECT
            1
          FROM public.message_moderation_state mms
        WHERE
          mms.message_id = e2.id) AS moderation_hidden
      FROM ((
        SELECT
          m2.id, m2.body, m2.created_at, m2.sender_id
        FROM public.messages m2
      WHERE
        m2.thread_id = tm.thread_id
        AND (m2.created_at, m2.id) <(tm.created_at, tm.id)
      ORDER BY m2.created_at DESC, m2.id DESC LIMIT 5)
UNION ALL
SELECT
  tm.id, tm.body, tm.created_at, tm.sender_id
UNION ALL (
  SELECT
    m2.id, m2.body, m2.created_at, m2.sender_id
  FROM public.messages m2
WHERE
  m2.thread_id = tm.thread_id
  AND (m2.created_at, m2.id) >(tm.created_at, tm.id)
ORDER BY m2.created_at ASC, m2.id ASC LIMIT 5)) e2
  LEFT JOIN public.profiles sp ON sp.id = e2.sender_id) mx))
FROM public.messages tm
WHERE
  tm.id = pc.message_id)
ELSE
  NULL
END)
FROM
  page_cycles pc
ORDER BY
  pc.opened_epoch ASC,
  pc.id ASC;
END
$$;

REVOKE ALL ON FUNCTION public.get_moderation_report_cycles(integer, text, text, text, uuid) FROM public, anon;

GRANT EXECUTE ON FUNCTION public.get_moderation_report_cycles(integer, text, text, text, uuid) TO authenticated;

-- Scheduled dispatch enqueue ---------------------------------------------------
CREATE OR REPLACE FUNCTION public.enqueue_moderation_email_dispatch()
  RETURNS void
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path = public, extensions, pg_temp
  AS $$
DECLARE
  v_url text;
  v_secret text;
BEGIN
  SELECT
    decrypted_secret
  INTO
    v_url
  FROM
    vault.decrypted_secrets
  WHERE
    name = 'moderation_email_dispatch_url'
  LIMIT 1;
  SELECT
    decrypted_secret
  INTO
    v_secret
  FROM
    vault.decrypted_secrets
  WHERE
    name = 'moderation_email_dispatch_secret'
  LIMIT 1;
  IF COALESCE(v_url, '') = '' OR COALESCE(v_secret, '') = '' THEN
    RETURN;
  END IF;
  PERFORM
    net.http_post(url := v_url, body := jsonb_build_object('limit', 10), headers := jsonb_build_object('Content-Type', 'application/json', 'x-moderation-email-secret', v_secret), timeout_milliseconds := 10000);
EXCEPTION
  WHEN OTHERS THEN
    RAISE WARNING 'moderation_email_dispatch_enqueue_failed sqlstate=%', SQLSTATE;
END
$$;

REVOKE ALL ON FUNCTION public.enqueue_moderation_email_dispatch() FROM public, anon, authenticated;

DO $$
BEGIN
  PERFORM
    cron.schedule('plateia_moderation_email_dispatch', '* * * * *', 'select public.enqueue_moderation_email_dispatch();');
EXCEPTION
  WHEN OTHERS THEN
    RAISE NOTICE 'cron scheduling skipped: %', SQLERRM;
END
$$;
