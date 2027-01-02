-- 0016_account_restrictions.sql — account suspension/ban standing, full lockout enforcement, and audit.
CREATE TABLE IF NOT EXISTS public.account_restrictions(
  user_id uuid PRIMARY KEY REFERENCES auth.users(id) ON DELETE CASCADE,
  kind text NOT NULL CHECK (kind IN ('suspended', 'banned')),
  suspended_until timestamptz,
  updated_by uuid REFERENCES auth.users(id) ON DELETE SET NULL,
  updated_at timestamptz NOT NULL DEFAULT now(),
  CONSTRAINT account_restrictions_state CHECK ((kind = 'suspended' AND suspended_until IS NOT NULL) OR (kind = 'banned' AND suspended_until IS NULL))
);

ALTER TABLE public.account_restrictions ENABLE ROW LEVEL SECURITY;

REVOKE ALL ON TABLE public.account_restrictions FROM public, anon, authenticated;

ALTER TABLE public.moderation_actions
  ADD COLUMN IF NOT EXISTS target_user_id uuid;

ALTER TABLE public.moderation_actions
  DROP CONSTRAINT IF EXISTS moderation_actions_action_type_check;

ALTER TABLE public.moderation_actions
  ADD CONSTRAINT moderation_actions_action_type_check CHECK (action_type IN ('resolve_cycle', 'hide_post', 'restore_post', 'hide_message', 'restore_message', 'suspend_user', 'lift_suspension', 'ban_user', 'unban_user'));

ALTER TABLE public.moderation_actions
  DROP CONSTRAINT IF EXISTS moderation_actions_shape;

ALTER TABLE public.moderation_actions
  ADD CONSTRAINT moderation_actions_shape CHECK ((action_type = 'resolve_cycle' AND cycle_id IS NOT NULL AND resolution IS NOT NULL AND target_user_id IS NULL) OR (action_type IN ('hide_post', 'restore_post') AND post_id IS NOT NULL AND cycle_id IS NULL AND message_id IS NULL AND resolution IS NULL AND target_user_id IS NULL) OR (action_type IN ('hide_message', 'restore_message') AND message_id IS NOT NULL AND post_id IS NULL AND cycle_id IS NULL AND resolution IS NULL AND target_user_id IS NULL) OR (action_type IN ('suspend_user', 'lift_suspension', 'ban_user', 'unban_user') AND target_user_id IS NOT NULL AND post_id IS NULL AND message_id IS NULL AND cycle_id IS NULL AND resolution IS NULL));

CREATE INDEX IF NOT EXISTS moderation_actions_target_user_idx ON public.moderation_actions(target_user_id, created_at);

CREATE OR REPLACE FUNCTION public._account_standing_kind(p_user uuid)
  RETURNS text
  LANGUAGE sql
  STABLE
  SECURITY DEFINER
  SET search_path = public, extensions, pg_temp
  AS $$
  SELECT
    CASE WHEN ar.user_id IS NULL THEN
      'active'
    WHEN ar.kind = 'banned' THEN
      'banned'
    WHEN ar.suspended_until > now() THEN
      'suspended'
    ELSE
      'active'
    END
  FROM(
    SELECT
      1 AS one) x
  LEFT JOIN public.account_restrictions ar ON ar.user_id = p_user;
$$;

REVOKE ALL ON FUNCTION public._account_standing_kind(uuid) FROM public, anon, authenticated;

CREATE OR REPLACE FUNCTION public._is_account_active()
  RETURNS boolean
  LANGUAGE sql
  STABLE
  SECURITY DEFINER
  SET search_path = public, extensions, pg_temp
  AS $$
  SELECT
    auth.uid() IS NOT NULL
    AND public._account_standing_kind(auth.uid()) = 'active';
$$;

REVOKE ALL ON FUNCTION public._is_account_active() FROM public, anon;

GRANT EXECUTE ON FUNCTION public._is_account_active() TO authenticated;

CREATE OR REPLACE FUNCTION public._assert_account_active()
  RETURNS void
  LANGUAGE plpgsql
  STABLE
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
  IF public._account_standing_kind(v_uid) <> 'active' THEN
    RAISE EXCEPTION 'account_restricted'
      USING ERRCODE = 'P0001';
  END IF;
END
$$;

REVOKE ALL ON FUNCTION public._assert_account_active() FROM public, anon, authenticated;

CREATE OR REPLACE FUNCTION public.get_my_account_standing()
  RETURNS TABLE(
    standing text,
    suspended_until timestamptz)
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path = public,
  extensions,
  pg_temp
  AS $$
DECLARE
  v_uid uuid := auth.uid();
  v_standing text := 'active';
  v_until timestamptz := NULL;
BEGIN
  IF v_uid IS NULL THEN
    RAISE EXCEPTION 'not_authenticated'
      USING ERRCODE = '28000';
  END IF;
  SELECT
    CASE WHEN ar.user_id IS NULL THEN
      'active'
    WHEN ar.kind = 'banned' THEN
      'banned'
    WHEN ar.suspended_until > now() THEN
      'suspended'
    ELSE
      'active'
    END,
    CASE WHEN ar.kind = 'suspended'
      AND ar.suspended_until > now() THEN
      ar.suspended_until
    ELSE
      NULL
    END
  INTO
    v_standing,
    v_until
  FROM (
    SELECT
      1 AS one) x
  LEFT JOIN public.account_restrictions ar ON ar.user_id = v_uid;
  RETURN QUERY
  SELECT
    v_standing,
    v_until;
END
$$;

REVOKE ALL ON FUNCTION public.get_my_account_standing() FROM public, anon;

GRANT EXECUTE ON FUNCTION public.get_my_account_standing() TO authenticated;

CREATE OR REPLACE FUNCTION public._moderator_begin_account_action(p_user_id uuid)
  RETURNS TABLE(
    current_standing text,
    current_suspended_until timestamptz)
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path = public,
  extensions,
  pg_temp
  AS $$
DECLARE
  v_uid uuid := auth.uid();
  v_locked uuid;
  v_kind text;
  v_until timestamptz;
  v_standing text := 'active';
BEGIN
  IF v_uid IS NULL THEN
    RAISE EXCEPTION 'not_authenticated'
      USING ERRCODE = '28000';
  END IF;
  IF public._account_standing_kind(v_uid) <> 'active' THEN
    RAISE EXCEPTION 'account_restricted'
      USING ERRCODE = 'P0001';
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
  IF p_user_id IS NULL THEN
    RAISE EXCEPTION 'user_unavailable'
      USING ERRCODE = 'P0001';
  END IF;
  IF p_user_id = v_uid THEN
    RAISE EXCEPTION 'cannot_restrict_self'
      USING ERRCODE = 'P0001';
  END IF;
  SELECT
    u.id
  INTO
    v_locked
  FROM
    auth.users u
  WHERE
    u.id = p_user_id
  FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'user_unavailable'
      USING ERRCODE = 'P0001';
  END IF;
  IF EXISTS (
    SELECT
      1
    FROM
      public.moderation_allowlist ma
    WHERE
      ma.user_id = p_user_id) THEN
  RAISE EXCEPTION 'moderator_target_forbidden'
  USING ERRCODE = 'P0001';
END IF;
  IF NOT EXISTS (
    SELECT
      1
    FROM
      public.report_cycles rc
      JOIN public.posts p ON p.id = rc.post_id
    WHERE
      p.author_id = p_user_id)
  AND NOT EXISTS (
    SELECT
      1
    FROM
      public.report_cycles rc
      JOIN public.messages m ON m.id = rc.message_id
    WHERE
      m.sender_id = p_user_id) THEN
  RAISE EXCEPTION 'user_not_report_linked'
  USING ERRCODE = 'P0001';
END IF;
  SELECT
    ar.kind,
    ar.suspended_until
  INTO
    v_kind,
    v_until
  FROM
    public.account_restrictions ar
  WHERE
    ar.user_id = p_user_id
  FOR UPDATE;
  IF FOUND THEN
    IF v_kind = 'banned' THEN
      v_standing := 'banned';
      v_until := NULL;
    ELSIF v_kind = 'suspended'
        AND v_until > now() THEN
        v_standing := 'suspended';
    ELSE
      v_standing := 'active';
      v_until := NULL;
    END IF;
  ELSE
    v_standing := 'active';
    v_until := NULL;
  END IF;
  RETURN QUERY
  SELECT
    v_standing,
    CASE WHEN v_standing = 'suspended' THEN
      v_until
    ELSE
      NULL
    END;
END
$$;

REVOKE ALL ON FUNCTION public._moderator_begin_account_action(uuid) FROM public, anon, authenticated;

CREATE OR REPLACE FUNCTION public.moderator_suspend_user(p_user_id uuid, p_days integer)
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
    VALUES ('suspend_user', v_uid, p_user_id, jsonb_build_object('standing', 'suspended', 'suspended_until', v_until));
END
$$;

CREATE OR REPLACE FUNCTION public.moderator_lift_suspension(p_user_id uuid)
  RETURNS void
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path = public, extensions, pg_temp
  AS $$
DECLARE
  v_uid uuid := auth.uid();
  v_standing text;
  v_old_until timestamptz;
BEGIN
  SELECT
    current_standing,
    current_suspended_until
  INTO
    v_standing,
    v_old_until
  FROM
    public._moderator_begin_account_action(p_user_id);
  IF v_standing <> 'suspended' THEN
    RAISE EXCEPTION 'user_not_suspended'
      USING ERRCODE = 'P0001';
  END IF;
  DELETE FROM public.account_restrictions
  WHERE user_id = p_user_id;
  INSERT INTO public.moderation_actions(action_type, actor_id, target_user_id, resulting_state)
    VALUES ('lift_suspension', v_uid, p_user_id, jsonb_build_object('standing', 'active'));
END
$$;

CREATE OR REPLACE FUNCTION public.moderator_ban_user(p_user_id uuid)
  RETURNS void
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path = public, extensions, pg_temp
  AS $$
DECLARE
  v_uid uuid := auth.uid();
  v_standing text;
  v_old_until timestamptz;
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
    VALUES ('ban_user', v_uid, p_user_id, jsonb_build_object('standing', 'banned'));
END
$$;

CREATE OR REPLACE FUNCTION public.moderator_unban_user(p_user_id uuid)
  RETURNS void
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path = public, extensions, pg_temp
  AS $$
DECLARE
  v_uid uuid := auth.uid();
  v_standing text;
  v_old_until timestamptz;
BEGIN
  SELECT
    current_standing,
    current_suspended_until
  INTO
    v_standing,
    v_old_until
  FROM
    public._moderator_begin_account_action(p_user_id);
  IF v_standing <> 'banned' THEN
    RAISE EXCEPTION 'user_not_banned'
      USING ERRCODE = 'P0001';
  END IF;
  DELETE FROM public.account_restrictions
  WHERE user_id = p_user_id;
  INSERT INTO public.moderation_actions(action_type, actor_id, target_user_id, resulting_state)
    VALUES ('unban_user', v_uid, p_user_id, jsonb_build_object('standing', 'active'));
END
$$;

REVOKE ALL ON FUNCTION public.moderator_suspend_user(uuid, integer) FROM public, anon;

GRANT EXECUTE ON FUNCTION public.moderator_suspend_user(uuid, integer) TO authenticated;

REVOKE ALL ON FUNCTION public.moderator_lift_suspension(uuid) FROM public, anon;

GRANT EXECUTE ON FUNCTION public.moderator_lift_suspension(uuid) TO authenticated;

REVOKE ALL ON FUNCTION public.moderator_ban_user(uuid) FROM public, anon;

GRANT EXECUTE ON FUNCTION public.moderator_ban_user(uuid) TO authenticated;

REVOKE ALL ON FUNCTION public.moderator_unban_user(uuid) FROM public, anon;

GRANT EXECUTE ON FUNCTION public.moderator_unban_user(uuid) TO authenticated;

-- guarded function: _can_read_message
CREATE OR REPLACE FUNCTION public._can_read_message(p_thread_id uuid, p_created_at timestamp with time zone)
  RETURNS boolean
  LANGUAGE sql
  STABLE
  SECURITY DEFINER
  SET search_path TO 'public', 'extensions', 'pg_temp'
  AS $function$
  SELECT
    public._is_account_active()
    AND public._is_message_visible_to(auth.uid(), p_thread_id, p_created_at);
$function$;

-- guarded function: _can_read_thread
CREATE OR REPLACE FUNCTION public._can_read_thread(p_thread_id uuid)
  RETURNS boolean
  LANGUAGE sql
  STABLE
  SECURITY DEFINER
  SET search_path TO 'public', 'extensions', 'pg_temp'
  AS $function$
  SELECT
    public._is_account_active()
    AND EXISTS(
      SELECT
        1
      FROM
        public.thread_participants tp
      WHERE
        tp.thread_id = p_thread_id
        AND tp.user_id = auth.uid()
        AND(tp.left_at IS NULL
          OR tp.left_reason = 'left'));
$function$;

-- guarded function: _can_send_message
CREATE OR REPLACE FUNCTION public._can_send_message(p_thread_id uuid)
  RETURNS boolean
  LANGUAGE plpgsql
  STABLE
  SECURITY DEFINER
  SET search_path TO 'public', 'extensions', 'pg_temp'
  AS $function$
DECLARE
  v_uid uuid := auth.uid();
  v_kind public.thread_kind;
  v_group_closed boolean;
BEGIN
  IF NOT public._is_account_active() THEN
    RETURN FALSE;
  END IF;
  IF v_uid IS NULL THEN
    RETURN FALSE;
  END IF;
  SELECT
    t.kind,
    t.closed_at IS NOT NULL
  INTO
    v_kind,
    v_group_closed
  FROM
    public.threads t
    JOIN public.thread_participants me ON me.thread_id = t.id
      AND me.user_id = v_uid
      AND me.left_at IS NULL
  WHERE
    t.id = p_thread_id;
  IF v_kind IS NULL THEN
    RETURN FALSE;
  END IF;
  IF v_kind = 'group' AND v_group_closed THEN
    RETURN FALSE;
  END IF;
  IF v_kind = 'direct' THEN
    IF EXISTS (
      SELECT
        1
      FROM
        public.thread_participants closed_tp
      WHERE
        closed_tp.thread_id = p_thread_id
        AND closed_tp.left_at IS NULL
        AND closed_tp.closed_at IS NOT NULL) THEN
    RETURN FALSE;
  END IF;
  RETURN NOT EXISTS (
    SELECT
      1
    FROM
      public.thread_participants other
      JOIN public.blocks b ON b.ended_at IS NULL
        AND ((b.performer_id = v_uid
            AND b.target_id = other.user_id)
          OR (b.performer_id = other.user_id
            AND b.target_id = v_uid))
    WHERE
      other.thread_id = p_thread_id
      AND other.user_id <> v_uid
      AND other.left_at IS NULL);
END IF;
  RETURN NOT EXISTS (
    SELECT
      1
    FROM
      public.thread_participants owner_tp
      JOIN public.blocks b ON b.ended_at IS NULL
        AND b.performer_id = owner_tp.user_id
        AND b.target_id = v_uid
    WHERE
      owner_tp.thread_id = p_thread_id
      AND owner_tp.role = 'owner'
      AND owner_tp.left_at IS NULL);
END
$function$;

-- guarded function: _is_thread_member
CREATE OR REPLACE FUNCTION public._is_thread_member(p_thread_id uuid)
  RETURNS boolean
  LANGUAGE sql
  STABLE
  SECURITY DEFINER
  SET search_path TO 'public', 'extensions', 'pg_temp'
  AS $function$
  SELECT
    public._is_account_active()
    AND EXISTS(
      SELECT
        1
      FROM
        public.thread_participants tp
      WHERE
        tp.thread_id = p_thread_id
        AND tp.user_id = auth.uid()
        AND tp.left_at IS NULL);
$function$;

-- guarded function: add_peer_to_post_group
CREATE OR REPLACE FUNCTION public.add_peer_to_post_group(p_thread_id uuid)
  RETURNS uuid
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO 'public', 'extensions', 'pg_temp'
  AS $function$
DECLARE
  v_uid uuid := auth.uid();
  t public.threads;
  v_post public.posts;
  v_peer uuid;
  v_group uuid;
BEGIN
  PERFORM
    public._assert_account_active();
  IF v_uid IS NULL THEN
    RAISE EXCEPTION 'not_authenticated'
      USING ERRCODE = '28000';
  END IF;
  SELECT
    *
  INTO
    t
  FROM
    public.threads
  WHERE
    id = p_thread_id;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'thread_not_found'
      USING ERRCODE = 'P0002';
  END IF;
  IF t.kind <> 'direct' THEN
    RAISE EXCEPTION 'not_direct_thread'
      USING ERRCODE = '22023';
  END IF;
  IF t.post_id IS NULL THEN
    RAISE EXCEPTION 'post_unavailable'
      USING ERRCODE = 'P0001';
  END IF;
  SELECT
    *
  INTO
    v_post
  FROM
    public.posts
  WHERE
    id = t.post_id
  FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'post_unavailable'
      USING ERRCODE = 'P0001';
  END IF;
  IF v_post.author_id <> v_uid THEN
    RAISE EXCEPTION 'forbidden'
      USING ERRCODE = '42501';
  END IF;
  IF NOT public._is_thread_member(p_thread_id) THEN
    RAISE EXCEPTION 'forbidden'
      USING ERRCODE = '42501';
  END IF;
  IF v_post.status <> 'open' OR v_post.expires_at <= now() OR EXISTS (
    SELECT
      1
    FROM
      public.post_moderation_state pms
    WHERE
      pms.post_id = v_post.id) THEN
    RAISE EXCEPTION 'post_unavailable'
      USING ERRCODE = 'P0001';
  END IF;
  SELECT
    tp.user_id
  INTO
    v_peer
  FROM
    public.thread_participants tp
  WHERE
    tp.thread_id = p_thread_id
    AND tp.user_id <> v_uid
    AND tp.left_at IS NULL
  LIMIT 1;
  IF v_peer IS NULL THEN
    RAISE EXCEPTION 'invalid_group_member'
      USING ERRCODE = '22023';
  END IF;
  IF NOT EXISTS (
    SELECT
      1
    FROM
      public.messages m
    WHERE
      m.thread_id = p_thread_id
      AND m.sender_id = v_peer) THEN
  RAISE EXCEPTION 'invalid_group_member'
    USING ERRCODE = '22023';
END IF;
  IF public._is_blocked_pair(v_uid, v_peer) THEN
    RAISE EXCEPTION 'invalid_group_member'
      USING ERRCODE = '22023';
  END IF;
  SELECT
    g.id
  INTO
    v_group
  FROM
    public.threads g
  WHERE
    g.kind = 'group'
    AND g.post_id = v_post.id;
  IF v_group IS NOT NULL AND EXISTS (
    SELECT
      1
    FROM
      public.thread_participants lp
    WHERE
      lp.thread_id = v_group AND lp.user_id = v_peer AND lp.left_at IS NOT NULL AND lp.left_reason = 'left') THEN
    RAISE EXCEPTION 'member_left'
      USING ERRCODE = '22023';
  END IF;
  IF v_group IS NULL THEN
    INSERT INTO public.threads(post_id, kind, created_by)
      VALUES (v_post.id, 'group', v_uid)
    RETURNING
      id
    INTO
      v_group;
    INSERT INTO public.thread_participants(thread_id, user_id, role)
      VALUES (v_group, v_uid, 'owner')
    ON CONFLICT (thread_id, user_id)
      DO UPDATE SET
        left_at = NULL,
        left_reason = NULL
      WHERE
        thread_participants.left_at IS NOT NULL;
  END IF;
INSERT INTO public.thread_participants(thread_id, user_id, role)
  VALUES (v_group, v_peer, 'member')
ON CONFLICT (thread_id, user_id)
  DO UPDATE SET
    left_at = NULL,
    left_reason = NULL,
    joined_at = now(),
    last_read_at = NULL
  WHERE
    thread_participants.left_at IS NOT NULL;
  RETURN v_group;
END
$function$;

-- guarded function: block_user
CREATE OR REPLACE FUNCTION public.block_user(p_target_id uuid)
  RETURNS void
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO 'public', 'extensions', 'pg_temp'
  AS $function$
DECLARE
  v_uid uuid := auth.uid();
BEGIN
  PERFORM
    public._assert_account_active();
  IF v_uid IS NULL THEN
    RAISE EXCEPTION 'not_authenticated'
      USING ERRCODE = '28000';
  END IF;
  IF p_target_id IS NULL OR p_target_id = v_uid OR NOT EXISTS (
    SELECT
      1
    FROM
      public.profiles p
    WHERE
      p.id = p_target_id) THEN
    RAISE EXCEPTION 'invalid_target'
      USING ERRCODE = '22023';
  END IF;
  INSERT INTO public.blocks(performer_id, target_id)
    VALUES (v_uid, p_target_id)
  ON CONFLICT (performer_id, target_id)
WHERE
  ended_at IS NULL
    DO NOTHING;
END
$function$;

-- guarded function: close_post
CREATE OR REPLACE FUNCTION public.close_post(p_post_id uuid)
  RETURNS void
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO 'public', 'extensions', 'pg_temp'
  AS $function$
BEGIN
  PERFORM
    public._assert_account_active();
  IF auth.uid() IS NULL THEN
    RAISE EXCEPTION 'not_authenticated'
      USING ERRCODE = '28000';
  END IF;
  UPDATE
    public.posts
  SET
    status = 'closed',
    updated_at = now()
  WHERE
    id = p_post_id
    AND author_id = auth.uid()
    AND status = 'open'
    AND NOT EXISTS(
      SELECT
        1
      FROM
        public.post_moderation_state pms
      WHERE
        pms.post_id = p_post_id);
  IF NOT FOUND THEN
    RAISE EXCEPTION 'not_closable'
      USING ERRCODE = 'P0001';
  END IF;
END
$function$;

-- guarded function: close_thread
CREATE OR REPLACE FUNCTION public.close_thread(p_thread_id uuid)
  RETURNS void
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO 'public', 'extensions', 'pg_temp'
  AS $function$
DECLARE
  v_uid uuid := auth.uid();
  v_kind public.thread_kind;
BEGIN
  PERFORM
    public._assert_account_active();
  IF v_uid IS NULL THEN
    RAISE EXCEPTION 'not_authenticated'
      USING ERRCODE = '28000';
  END IF;
  SELECT
    t.kind
  INTO
    v_kind
  FROM
    public.threads t
  WHERE
    t.id = p_thread_id;
  IF v_kind IS NULL THEN
    RAISE EXCEPTION 'thread_not_found'
      USING ERRCODE = 'P0002';
  END IF;
  IF v_kind = 'direct' THEN
    UPDATE
      public.thread_participants tp
    SET
      closed_at = COALESCE(tp.closed_at, now())
    WHERE
      tp.thread_id = p_thread_id
      AND tp.user_id = v_uid
      AND tp.left_at IS NULL;
    IF NOT FOUND THEN
      RAISE EXCEPTION 'forbidden'
        USING ERRCODE = '42501';
    END IF;
  ELSE
    UPDATE
      public.threads t
    SET
      closed_at = COALESCE(t.closed_at, now())
    WHERE
      t.id = p_thread_id
      AND EXISTS (
        SELECT
          1
        FROM
          public.thread_participants tp
        WHERE
          tp.thread_id = t.id
          AND tp.user_id = v_uid
          AND tp.role = 'owner'
          AND tp.left_at IS NULL);
    IF NOT FOUND THEN
      RAISE EXCEPTION 'forbidden'
        USING ERRCODE = '42501';
    END IF;
  END IF;
END
$function$;

-- guarded function: count_my_interested
CREATE OR REPLACE FUNCTION public.count_my_interested()
  RETURNS integer
  LANGUAGE sql
  SECURITY DEFINER
  SET search_path TO 'public', 'extensions', 'pg_temp'
  AS $function$
  SELECT
    public._assert_account_active();
    SELECT
      count(*)::int
    FROM
      public.swipes s
      JOIN public.posts p ON p.id = s.post_id
    WHERE
      s.user_id = auth.uid()
      AND s.direction = 'interested'
      AND p.status = 'open'
      AND p.expires_at > now()
      AND NOT EXISTS(
        SELECT
          1
        FROM
          public.post_moderation_state pms
        WHERE
          pms.post_id = p.id)
      AND NOT public._is_blocked_pair(auth.uid(), p.author_id)
      AND NOT EXISTS(
        SELECT
          1
        FROM
          public.threads t
        WHERE
          t.post_id = p.id
          AND t.kind = 'direct'
          AND EXISTS(
            SELECT
              1
            FROM
              public.thread_participants tp
            WHERE
              tp.thread_id = t.id
              AND tp.user_id = auth.uid()
              AND tp.left_at IS NULL));
$function$;

-- guarded function: count_unread_threads
CREATE OR REPLACE FUNCTION public.count_unread_threads()
  RETURNS integer
  LANGUAGE sql
  SECURITY DEFINER
  SET search_path TO 'public', 'extensions', 'pg_temp'
  AS $function$
  SELECT
    public._assert_account_active();
    SELECT
      public._unread_thread_count_for(auth.uid());
$function$;

-- guarded function: create_post
CREATE OR REPLACE FUNCTION public.create_post(p_text text, p_ttl_seconds integer, p_nsfw boolean, p_lang text, p_is_remote boolean, p_longitude double precision, p_latitude double precision, p_area_label text)
  RETURNS uuid
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO 'public', 'extensions', 'pg_temp'
  AS $function$
DECLARE
  v_uid uuid := auth.uid();
  v_allowed integer[] := ARRAY[300, 1800, 3600, 10800, 21600, 43200, 86400, 259200, 604800, 1209600, 2592000];
  v_recent integer;
  v_remote boolean := COALESCE(p_is_remote, FALSE);
  v_loc extensions.geography;
  v_id uuid;
BEGIN
  PERFORM
    public._assert_account_active();
  IF v_uid IS NULL THEN
    RAISE EXCEPTION 'not_authenticated'
      USING ERRCODE = '28000';
  END IF;
  IF p_text IS NULL OR char_length(btrim(p_text)) = 0 OR char_length(p_text) > 500 THEN
    RAISE EXCEPTION 'invalid_text'
      USING ERRCODE = '22023';
  END IF;
  IF p_ttl_seconds IS NULL OR NOT (p_ttl_seconds = ANY (v_allowed)) THEN
    RAISE EXCEPTION 'invalid_ttl'
      USING ERRCODE = '22023';
  END IF;
  IF p_lang IS NULL OR p_lang !~ '^[a-z]{2,3}$' THEN
    RAISE EXCEPTION 'invalid_lang'
      USING ERRCODE = '22023';
  END IF;
  IF v_remote AND ((p_longitude IS NOT NULL OR p_latitude IS NOT NULL) OR p_area_label IS NOT NULL) THEN
    RAISE EXCEPTION 'remote_has_location'
      USING ERRCODE = '22023';
  END IF;

  SELECT
    count(*)
  INTO
    v_recent
  FROM
    public.posts
  WHERE
    author_id = v_uid
    AND created_at > now() - INTERVAL '24 hours';
  IF v_recent >= 10 THEN
    RAISE EXCEPTION 'rate_limited'
      USING ERRCODE = '42901';
  END IF;

  IF NOT v_remote AND p_longitude IS NOT NULL AND p_latitude IS NOT NULL THEN
    v_loc := extensions.st_point(p_longitude, p_latitude)::extensions.geography;
  END IF;

  INSERT INTO public.posts(author_id, text, lang, nsfw, is_remote, location, area_label, expires_at)
    VALUES (v_uid, btrim(p_text), p_lang, COALESCE(p_nsfw, FALSE), v_remote, v_loc, CASE WHEN v_remote THEN
        NULL
      ELSE
        p_area_label
      END, now() + make_interval(secs => p_ttl_seconds))
  RETURNING
    id
  INTO
    v_id;

  RETURN v_id;
END
$function$;

-- guarded function: delete_push_subscription
CREATE OR REPLACE FUNCTION public.delete_push_subscription(p_endpoint text)
  RETURNS void
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO 'public', 'extensions', 'pg_temp'
  AS $function$
DECLARE
  v_uid uuid := auth.uid();
BEGIN
  PERFORM
    public._assert_account_active();
  IF v_uid IS NULL THEN
    RAISE EXCEPTION 'not_authenticated'
      USING ERRCODE = '28000';
  END IF;
  DELETE FROM public.push_subscriptions s
  WHERE s.endpoint = p_endpoint
    AND s.user_id = v_uid;
END
$function$;

-- guarded function: discard_interested
CREATE OR REPLACE FUNCTION public.discard_interested(p_post_id uuid)
  RETURNS void
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO 'public', 'extensions', 'pg_temp'
  AS $function$
BEGIN
  PERFORM
    public._assert_account_active();
  IF auth.uid() IS NULL THEN
    RAISE EXCEPTION 'not_authenticated'
      USING ERRCODE = '28000';
  END IF;
  UPDATE
    public.swipes
  SET
    direction = 'skipped'
  WHERE
    user_id = auth.uid()
    AND post_id = p_post_id
    AND direction = 'interested';
END
$function$;

-- guarded function: ensure_post_group
CREATE OR REPLACE FUNCTION public.ensure_post_group(p_post_id uuid)
  RETURNS uuid
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO 'public', 'extensions', 'pg_temp'
  AS $function$
DECLARE
  v_uid uuid := auth.uid();
  v_author uuid;
  v_thread uuid;
  v_post_hidden boolean;
BEGIN
  PERFORM
    public._assert_account_active();
  IF v_uid IS NULL THEN
    RAISE EXCEPTION 'not_authenticated'
      USING ERRCODE = '28000';
  END IF;
  SELECT
    p.author_id,
    EXISTS (
      SELECT
        1
      FROM
        public.post_moderation_state pms
      WHERE
        pms.post_id = p.id)
  INTO
    v_author,
    v_post_hidden
  FROM
    public.posts p
  WHERE
    p.id = p_post_id
  FOR UPDATE;
  IF v_author IS NULL THEN
    RAISE EXCEPTION 'post_unavailable'
      USING ERRCODE = 'P0001';
  END IF;
  IF v_author <> v_uid THEN
    RAISE EXCEPTION 'forbidden'
      USING ERRCODE = '42501';
  END IF;
  SELECT
    t.id
  INTO
    v_thread
  FROM
    public.threads t
  WHERE
    t.kind = 'group'
    AND t.post_id = p_post_id;
  IF v_thread IS NULL THEN
    IF v_post_hidden THEN
      RAISE EXCEPTION 'post_unavailable'
        USING ERRCODE = 'P0001';
    END IF;
    INSERT INTO public.threads(post_id, kind, created_by)
      VALUES (p_post_id, 'group', v_uid)
    RETURNING
      id
    INTO
      v_thread;
    INSERT INTO public.thread_participants(thread_id, user_id, role)
      VALUES (v_thread, v_uid, 'owner')
    ON CONFLICT (thread_id, user_id)
      DO UPDATE SET
        left_at = NULL,
        left_reason = NULL
      WHERE
        thread_participants.left_at IS NOT NULL;
  END IF;
  RETURN v_thread;
END
$function$;

-- guarded function: get_deck
CREATE OR REPLACE FUNCTION public.get_deck(p_reach text, p_sort text, p_radius_km integer, p_include_nsfw boolean, p_languages text[] DEFAULT NULL::TEXT[], p_limit integer DEFAULT NULL::INTEGER, p_cursor text DEFAULT NULL::TEXT)
  RETURNS TABLE(
    post_id uuid,
    post_text text,
    lang text,
    nsfw boolean,
    is_remote boolean,
    area_label text,
    distance_m integer,
    created_at timestamp with time zone,
    expires_at timestamp with time zone,
    interested_count integer,
    row_cursor text)
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO 'public',
  'extensions',
  'pg_temp'
  AS $function$
DECLARE
  v_uid uuid := auth.uid();
  v_loc extensions.geography;
  v_area text;
  v_radius integer := GREATEST(1, LEAST(COALESCE(p_radius_km, 25), 100));
  v_reach text := COALESCE(p_reach, 'near');
  v_sort text := COALESCE(p_sort, 'recent');
  v_limit integer := GREATEST(1, LEAST(COALESCE(p_limit, 30), 100));
  v_cur_k1 numeric;
  v_cur_k2 numeric;
  v_cur_id uuid;
  v_parts text[];
BEGIN
  PERFORM
    public._assert_account_active();
  IF v_uid IS NULL THEN
    RAISE EXCEPTION 'not_authenticated'
      USING ERRCODE = '28000';
  END IF;
  SELECT
    pr.location,
    pr.area_label
  INTO
    v_loc,
    v_area
  FROM
    public.profiles pr
  WHERE
    pr.id = v_uid;

  IF p_cursor IS NOT NULL AND p_cursor <> '' THEN
    v_parts := string_to_array(p_cursor, '|');
    IF v_sort = 'nearest' THEN
      v_cur_k1 := v_parts[1]::numeric;
      v_cur_k2 := v_parts[2]::numeric;
      v_cur_id := v_parts[3]::uuid;
    ELSE
      v_cur_k1 := v_parts[1]::numeric;
      v_cur_id := v_parts[2]::uuid;
    END IF;
  END IF;

  RETURN QUERY WITH base AS (
    SELECT
      p.id,
      p.text,
      p.lang,
      p.nsfw,
      p.is_remote,
      p.area_label,
      CASE WHEN p.is_remote
        OR p.location IS NULL
        OR v_loc IS NULL THEN
        NULL
      ELSE
        round(extensions.st_distance(p.location, v_loc) / 1000.0)::int
      END AS distance_m,
      p.created_at,
      p.expires_at,
      p.interested_count,
      - EXTRACT(EPOCH FROM p.created_at) AS neg_epoch,
      COALESCE(
        CASE WHEN p.is_remote
          OR p.location IS NULL
          OR v_loc IS NULL THEN
          NULL
        ELSE
          extensions.st_distance(p.location, v_loc)
        END, 1e12::double precision)::numeric AS sort_dist
    FROM
      public.posts p
      -- Author-exists guard only: no author columns are returned to the client.
      JOIN public.profiles au ON au.id = p.author_id
    WHERE
      p.status = 'open'
      AND p.expires_at > now()
      AND NOT EXISTS (
        SELECT
          1
        FROM
          public.post_moderation_state pms
        WHERE
          pms.post_id = p.id)
        AND p.author_id <> v_uid
        AND NOT public._is_blocked_pair(v_uid, p.author_id)
        AND NOT EXISTS (
          SELECT
            1
          FROM
            public.swipes s
          WHERE
            s.post_id = p.id
            AND s.user_id = v_uid)
          AND (p_include_nsfw
            OR p.nsfw = FALSE)
          AND (p_languages IS NULL
            OR array_length(p_languages, 1) IS NULL
            OR p.lang = ANY (p_languages))
          AND (
            CASE v_reach
            WHEN 'near' THEN
              (NOT p.is_remote)
              AND ((p.location IS NOT NULL
                  AND v_loc IS NOT NULL
                  AND extensions.st_dwithin(p.location, v_loc, v_radius * 1000))
                OR (p.location IS NULL
                  AND p.area_label IS NOT NULL
                  AND v_area IS NOT NULL
                  AND lower(p.area_label) = lower(v_area)))
            WHEN 'remote' THEN
              p.is_remote
            ELSE
              p.is_remote
              OR ((NOT p.is_remote)
                AND ((p.location IS NOT NULL
                    AND v_loc IS NOT NULL
                    AND extensions.st_dwithin(p.location, v_loc, v_radius * 1000))
                  OR (p.location IS NULL
                    AND p.area_label IS NOT NULL
                    AND v_area IS NOT NULL
                    AND lower(p.area_label) = lower(v_area))))
            END))
    SELECT
      b.id,
      b.text,
      b.lang,
      b.nsfw,
      b.is_remote,
      b.area_label,
      b.distance_m,
      b.created_at,
      b.expires_at,
      b.interested_count,
      CASE WHEN v_sort = 'nearest' THEN
        format('%s|%s|%s', b.sort_dist, b.neg_epoch, b.id)
      ELSE
        format('%s|%s', b.neg_epoch, b.id)
      END AS row_cursor
    FROM
      base b
    WHERE
      p_cursor IS NULL
      OR p_cursor = ''
      OR (v_sort = 'nearest'
        AND (b.sort_dist,
          b.neg_epoch,
          b.id) >(v_cur_k1,
          v_cur_k2,
          v_cur_id))
      OR (v_sort <> 'nearest'
        AND (b.neg_epoch,
          b.id) >(v_cur_k1,
          v_cur_id))
    ORDER BY
      CASE WHEN v_sort = 'nearest' THEN
        b.sort_dist
      ELSE
        NULL
      END ASC,
      b.neg_epoch ASC,
      b.id ASC
    LIMIT v_limit;
END
$function$;

-- guarded function: get_interested
CREATE OR REPLACE FUNCTION public.get_interested(p_limit integer DEFAULT NULL::INTEGER, p_cursor text DEFAULT NULL::TEXT)
  RETURNS TABLE(
    post_id uuid,
    post_text text,
    lang text,
    nsfw boolean,
    is_remote boolean,
    area_label text,
    distance_m integer,
    created_at timestamp with time zone,
    expires_at timestamp with time zone,
    interested_count integer,
    thread_id uuid,
    row_cursor text)
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO 'public',
  'extensions',
  'pg_temp'
  AS $function$
DECLARE
  v_uid uuid := auth.uid();
  v_loc extensions.geography;
  v_limit integer := GREATEST(1, LEAST(COALESCE(p_limit, 30), 100));
  v_cur_k1 numeric;
  v_cur_id uuid;
  v_parts text[];
BEGIN
  PERFORM
    public._assert_account_active();
  IF v_uid IS NULL THEN
    RAISE EXCEPTION 'not_authenticated'
      USING ERRCODE = '28000';
  END IF;
  SELECT
    pr.location
  INTO
    v_loc
  FROM
    public.profiles pr
  WHERE
    pr.id = v_uid;

  IF p_cursor IS NOT NULL AND p_cursor <> '' THEN
    v_parts := string_to_array(p_cursor, '|');
    v_cur_k1 := v_parts[1]::numeric;
    v_cur_id := v_parts[2]::uuid;
  END IF;

  RETURN QUERY WITH base AS (
    SELECT
      p.id,
      p.text,
      p.lang,
      p.nsfw,
      p.is_remote,
      p.area_label,
      CASE WHEN p.is_remote
        OR p.location IS NULL
        OR v_loc IS NULL THEN
        NULL
      ELSE
        round(extensions.st_distance(p.location, v_loc) / 1000.0)::int
      END AS distance_m,
      p.created_at,
      p.expires_at,
      p.interested_count,
(
        -- Any direct thread between me and this post's author: the shortlist
        -- button reads "Go to chat" instead of "Start chat" when one exists.
        SELECT
          t.id
        FROM
          public.threads t
        WHERE
          t.post_id = p.id
          AND t.kind = 'direct'
          AND EXISTS (
            SELECT
              1
            FROM
              public.thread_participants tp
            WHERE
              tp.thread_id = t.id
              AND tp.user_id = v_uid
              AND tp.left_at IS NULL)
          LIMIT 1) AS thread_id,
      - EXTRACT(EPOCH FROM p.created_at) AS neg_epoch
    FROM
      public.swipes s
      JOIN public.posts p ON p.id = s.post_id
      -- Author-exists guard only: no author columns are returned to the client.
      JOIN public.profiles au ON au.id = p.author_id
    WHERE
      s.user_id = v_uid
      AND s.direction = 'interested'
      AND p.status = 'open'
      AND p.expires_at > now()
      AND NOT EXISTS (
        SELECT
          1
        FROM
          public.post_moderation_state pms
        WHERE
          pms.post_id = p.id)
        AND NOT public._is_blocked_pair(v_uid, p.author_id))
  SELECT
    b.id,
    b.text,
    b.lang,
    b.nsfw,
    b.is_remote,
    b.area_label,
    b.distance_m,
    b.created_at,
    b.expires_at,
    b.interested_count,
    b.thread_id,
    format('%s|%s', b.neg_epoch, b.id)
FROM
  base b
WHERE
  p_cursor IS NULL
    OR p_cursor = ''
    OR (b.neg_epoch,
      b.id) >(v_cur_k1,
      v_cur_id)
  ORDER BY
    b.neg_epoch ASC,
    b.id ASC
  LIMIT v_limit;
END
$function$;

-- guarded function: get_moderation_report_cycles
CREATE OR REPLACE FUNCTION public.get_moderation_report_cycles(p_limit integer DEFAULT 20, p_cursor text DEFAULT NULL::TEXT)
  RETURNS TABLE(
    row_cursor text,
    CYCLE jsonb)
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO 'public',
  'extensions',
  'pg_temp'
  AS $function$
DECLARE
  v_uid uuid := auth.uid();
  v_limit integer := GREATEST(1, LEAST(COALESCE(p_limit, 20), 100));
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
RETURN QUERY WITH eligible AS (
  SELECT
    rc.id,
    rc.post_id,
    rc.message_id,
    rc.opened_at,
(EXTRACT(EPOCH FROM rc.opened_at))::numeric AS opened_epoch,
    count(r.id)::int AS report_count
  FROM
    public.report_cycles rc
    JOIN public.reports r ON r.cycle_id = rc.id
  WHERE
    rc.closed_at IS NULL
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
              m.id = rc.message_id)))
      GROUP BY
        rc.id,
        rc.post_id,
        rc.message_id,
        rc.opened_at
),
page_cycles AS (
  SELECT
    e.*,
    CASE WHEN e.post_id IS NOT NULL THEN
    (
      SELECT
        p.author_id
      FROM
        public.posts p
      WHERE
        p.id = e.post_id)
    ELSE
      (
        SELECT
          m.sender_id
        FROM
          public.messages m
        WHERE
          m.id = e.message_id)
    END AS target_user_id
  FROM
    eligible e
  WHERE
    p_cursor IS NULL
    OR p_cursor = ''
    OR (e.opened_epoch,
      e.id) >(v_cur_epoch,
      v_cur_id)
  ORDER BY
    e.opened_epoch ASC,
    e.id ASC
  LIMIT v_limit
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
  AND ar.suspended_until > now()), 'opened_at', pc.opened_at, 'report_count', pc.report_count, 'reports',(
  SELECT
    COALESCE(jsonb_agg(jsonb_build_object('reporter_handle', rp.handle, 'reason_code', r.reason_code, 'details', r.details, 'created_at', r.created_at)
    ORDER BY r.created_at ASC, r.id ASC), '[]'::jsonb)
  FROM public.reports r
  LEFT JOIN public.profiles rp ON rp.id = r.reporter_id
WHERE
  r.cycle_id = pc.id), 'post', CASE WHEN pc.post_id IS NOT NULL THEN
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
$function$;

-- guarded function: get_my_blocks
CREATE OR REPLACE FUNCTION public.get_my_blocks()
  RETURNS TABLE(
    target_id uuid,
    handle text,
    started_at timestamp with time zone)
  LANGUAGE sql
  STABLE
  SECURITY DEFINER
  SET search_path TO 'public',
  'extensions',
  'pg_temp'
  AS $function$
  SELECT
    public._assert_account_active();
    SELECT
      b.target_id,
      p.handle,
      b.started_at
    FROM
      public.blocks b
      JOIN public.profiles p ON p.id = b.target_id
    WHERE
      b.performer_id = auth.uid()
      AND b.ended_at IS NULL
    ORDER BY
      b.started_at DESC,
      p.handle,
      b.target_id;
$function$;

-- guarded function: get_my_posts
CREATE OR REPLACE FUNCTION public.get_my_posts()
  RETURNS TABLE(
    id uuid,
    text text,
    lang text,
    nsfw boolean,
    is_remote boolean,
    area_label text,
    status post_status,
    expires_at timestamp with time zone,
    created_at timestamp with time zone,
    interested_count integer,
    moderation_hidden boolean)
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO 'public',
  'extensions',
  'pg_temp'
  AS $function$
DECLARE
  v_uid uuid := auth.uid();
BEGIN
  PERFORM
    public._assert_account_active();
  IF v_uid IS NULL THEN
    RAISE EXCEPTION 'not_authenticated'
      USING ERRCODE = '28000';
  END IF;
  RETURN QUERY
  SELECT
    p.id,
    p.text,
    p.lang,
    p.nsfw,
    p.is_remote,
    p.area_label,
    p.status,
    p.expires_at,
    p.created_at,
    p.interested_count,
    EXISTS (
      SELECT
        1
      FROM
        public.post_moderation_state pms
      WHERE
        pms.post_id = p.id)
  FROM
    public.posts p
  WHERE
    p.author_id = v_uid
  ORDER BY
    p.created_at DESC;
END
$function$;

-- guarded function: get_my_profile
CREATE OR REPLACE FUNCTION public.get_my_profile()
  RETURNS TABLE(
    id uuid,
    handle text,
    area_label text,
    languages text[],
    locale text,
    verified boolean,
    has_location boolean)
  LANGUAGE sql
  SECURITY DEFINER
  SET search_path TO 'public',
  'extensions',
  'pg_temp'
  AS $function$
  SELECT
    public._assert_account_active();
    SELECT
      p.id,
      p.handle,
      p.area_label,
      p.languages,
      p.locale,
      p.verified,
(p.location IS NOT NULL)
    FROM
      public.profiles p
    WHERE
      p.id = auth.uid();
$function$;

-- guarded function: get_my_threads
CREATE OR REPLACE FUNCTION public.get_my_threads(p_limit integer DEFAULT NULL::INTEGER, p_cursor text DEFAULT NULL::TEXT, p_role text DEFAULT NULL::TEXT, p_post_id uuid DEFAULT NULL::UUID, p_user_id uuid DEFAULT NULL::UUID)
  RETURNS TABLE(
    thread_id uuid,
    post_id uuid,
    post_excerpt text,
    other_handle text,
    other_user_id uuid,
    last_body text,
    last_at timestamp with time zone,
    kind text,
    member_count integer,
    unread boolean,
    my_role text,
    post_unavailable boolean,
    other_blocked boolean,
    my_status text,
    chat_closed boolean,
    last_message_moderation_hidden boolean,
    row_cursor text)
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO 'public',
  'extensions',
  'pg_temp'
  AS $function$
DECLARE
  v_uid uuid := auth.uid();
  v_limit integer := GREATEST(1, LEAST(COALESCE(p_limit, 30), 100));
  v_cur_k1 numeric;
  v_cur_id uuid;
  v_parts text[];
BEGIN
  PERFORM
    public._assert_account_active();
  IF v_uid IS NULL THEN
    RAISE EXCEPTION 'not_authenticated'
      USING ERRCODE = '28000';
  END IF;
  IF p_cursor IS NOT NULL AND p_cursor <> '' THEN
    v_parts := string_to_array(p_cursor, '|');
    v_cur_k1 := v_parts[1]::numeric;
    v_cur_id := v_parts[2]::uuid;
  END IF;

  RETURN QUERY WITH mine_base AS (
    SELECT
      t.id,
      t.post_id,
      t.kind,
      t.created_at,
      vp.left_at AS viewer_left_at,
      vp.left_reason AS viewer_left_reason,
      CASE WHEN t.kind = 'group' THEN
        t.closed_at IS NOT NULL
      ELSE
        EXISTS (
          SELECT
            1
          FROM
            public.thread_participants cp
          WHERE
            cp.thread_id = t.id
            AND cp.left_at IS NULL
            AND cp.closed_at IS NOT NULL)
      END AS thread_closed,
(
        SELECT
          b.started_at
        FROM
          public.thread_participants owner_tp
          JOIN public.blocks b ON b.ended_at IS NULL
            AND b.performer_id = owner_tp.user_id
            AND b.target_id = v_uid
        WHERE
          owner_tp.thread_id = t.id
          AND owner_tp.role = 'owner'
          AND owner_tp.left_at IS NULL
        LIMIT 1) AS block_frozen_at,
(
        SELECT
          tp.user_id
        FROM
          public.thread_participants tp
        WHERE
          tp.thread_id = t.id
          AND tp.user_id <> v_uid
          AND tp.left_at IS NULL
        LIMIT 1) AS other_id
    FROM
      public.threads t
      JOIN public.thread_participants vp ON vp.thread_id = t.id
        AND vp.user_id = v_uid
        AND (vp.left_at IS NULL
          OR vp.left_reason = 'left')
),
mine AS (
  SELECT
    mine_base.*,
    CASE WHEN mine_base.viewer_left_at IS NULL THEN
      mine_base.block_frozen_at
    WHEN mine_base.block_frozen_at IS NULL THEN
      mine_base.viewer_left_at
    ELSE
      LEAST(mine_base.viewer_left_at, mine_base.block_frozen_at)
    END AS frozen_at,
    CASE WHEN mine_base.viewer_left_at IS NULL THEN
    (
      SELECT
        count(*)::int
      FROM
        public.thread_participants tp
    WHERE
      tp.thread_id = mine_base.id
      AND tp.left_at IS NULL)
    ELSE
      (
        SELECT
          count(*)::int
        FROM
          public.thread_participants tp
        WHERE
          tp.thread_id = mine_base.id
          AND tp.joined_at <= mine_base.viewer_left_at
          AND (tp.left_at IS NULL
            OR tp.left_at > mine_base.viewer_left_at))
    END AS member_count
  FROM
    mine_base
),
filtered AS (
  SELECT
    mine.*,
(
      SELECT
        max(m.created_at)
      FROM
        public.messages m
      WHERE
        m.thread_id = mine.id
        AND (mine.frozen_at IS NULL
          OR m.created_at <= mine.frozen_at)) AS last_msg_at
  FROM
    mine
),
mine_visible AS (
  SELECT
    f.*
  FROM
    filtered f
  WHERE
    EXISTS (
      SELECT
        1
      FROM
        public.messages m
      WHERE
        m.thread_id = f.id
        AND (f.frozen_at IS NULL
          OR m.created_at <= f.frozen_at))
      OR (f.kind = 'group'
        AND f.member_count > 1)
      OR (f.kind = 'group'
        AND f.viewer_left_at IS NOT NULL)
),
ROWS AS (
  SELECT
    mv.id,
    mv.post_id,
(
      SELECT
      LEFT (p.text,
        80)
    FROM
      public.posts p
    WHERE
      p.id = mv.post_id
      AND NOT public._is_blocked_pair(v_uid, p.author_id)
      AND NOT EXISTS (
        SELECT
          1
        FROM
          public.post_moderation_state pms
        WHERE
          pms.post_id = p.id)) AS post_excerpt,
(
        SELECT
          EXISTS (
            SELECT
              1
            FROM
              public.posts p
            WHERE
              p.id = mv.post_id
              AND (public._is_blocked_pair(v_uid, p.author_id)
                OR EXISTS (
                  SELECT
                    1
                  FROM
                    public.post_moderation_state pms
                  WHERE
                    pms.post_id = p.id)))) AS post_unavailable,
            CASE WHEN mv.kind = 'direct'
              AND EXISTS (
                SELECT
                  1
                FROM
                  public.messages m
                WHERE
                  m.thread_id = mv.id
                  AND m.sender_id = mv.other_id) THEN
                (
                  SELECT
                    pr.handle
                  FROM
                    public.profiles pr
                  WHERE
                    pr.id = mv.other_id)
            ELSE
              NULL
            END AS other_handle,
            CASE WHEN mv.kind = 'direct'
              AND EXISTS (
                SELECT
                  1
                FROM
                  public.messages m
                WHERE
                  m.thread_id = mv.id
                  AND m.sender_id = mv.other_id) THEN
              mv.other_id
            ELSE
              NULL
            END AS other_user_id,
(
              SELECT
                CASE WHEN mms.message_id IS NOT NULL THEN
                  NULL
                ELSE
                  m.body
                END
              FROM
                public.messages m
              LEFT JOIN public.message_moderation_state mms ON mms.message_id = m.id
            WHERE
              m.thread_id = mv.id
              AND (mv.frozen_at IS NULL
                OR m.created_at <= mv.frozen_at)
            ORDER BY
              m.created_at DESC
            LIMIT 1) AS last_body,
        COALESCE((
          SELECT
            mms.message_id IS NOT NULL
          FROM public.messages m
        LEFT JOIN public.message_moderation_state mms ON mms.message_id = m.id
      WHERE
        m.thread_id = mv.id
        AND (mv.frozen_at IS NULL
          OR m.created_at <= mv.frozen_at)
      ORDER BY m.created_at DESC LIMIT 1), FALSE) AS last_message_moderation_hidden,
        COALESCE(mv.last_msg_at, mv.created_at) AS last_at,
        mv.kind::text AS kind,
        mv.member_count,
(
          SELECT
            tp.last_read_at
          FROM
            public.thread_participants tp
          WHERE
            tp.thread_id = mv.id
            AND tp.user_id = v_uid
            AND tp.left_at IS NULL) AS last_read_at,
          mv.created_at,
          mv.last_msg_at,
          mv.other_id,
          mv.frozen_at,
          mv.viewer_left_at,
          CASE WHEN mv.kind = 'direct'
            AND mv.other_id IS NOT NULL
            AND EXISTS (
              SELECT
                1
              FROM
                public.blocks b
              WHERE
                b.ended_at IS NULL
                AND b.performer_id = v_uid
                AND b.target_id = mv.other_id) THEN
            TRUE
          ELSE
            FALSE
          END AS other_blocked,
          CASE WHEN mv.viewer_left_at IS NULL THEN
            'active'
          ELSE
            'left'
          END AS my_status,
          mv.thread_closed AS chat_closed
        FROM
          mine_visible mv
)
    SELECT
      r.id,
      r.post_id,
      r.post_excerpt,
      r.other_handle,
      r.other_user_id,
      r.last_body,
      r.last_at,
      r.kind,
      r.member_count,
      CASE WHEN r.viewer_left_at IS NOT NULL THEN
        FALSE
      ELSE
        EXISTS (
          SELECT
            1
          FROM
            public.messages m
          WHERE
            m.thread_id = r.id
            AND m.sender_id <> v_uid
            AND (r.frozen_at IS NULL
              OR m.created_at <= r.frozen_at)
            AND m.created_at > COALESCE(r.last_read_at, 'epoch'::timestamptz))
      END AS unread,
      CASE WHEN EXISTS (
        SELECT
          1
        FROM
          public.posts p
        WHERE
          p.id = r.post_id
          AND p.author_id = v_uid) THEN
        'author'
      ELSE
        'responder'
      END AS my_role,
      r.post_unavailable,
      r.other_blocked,
      r.my_status,
      r.chat_closed,
      r.last_message_moderation_hidden,
      format('%s|%s', - EXTRACT(EPOCH FROM COALESCE(r.last_msg_at, r.created_at)), r.id)
  FROM
    ROWS r
  WHERE (p_role IS NULL
    OR CASE WHEN EXISTS (
      SELECT
        1
      FROM
        public.posts p
      WHERE
        p.id = r.post_id
        AND p.author_id = v_uid) THEN
      'author'
    ELSE
      'responder'
    END = p_role)
AND (p_post_id IS NULL
  OR r.post_id = p_post_id)
AND (p_user_id IS NULL
  OR EXISTS (
    SELECT
      1
    FROM
      public.thread_participants tp_filter
    WHERE
      tp_filter.thread_id = r.id
      AND tp_filter.user_id = p_user_id))
AND (p_cursor IS NULL
  OR p_cursor = ''
  OR (- EXTRACT(EPOCH FROM COALESCE(r.last_msg_at, r.created_at)),
    r.id) >(v_cur_k1,
    v_cur_id))
ORDER BY
  - EXTRACT(EPOCH FROM COALESCE(r.last_msg_at, r.created_at)) ASC,
  r.id ASC
LIMIT v_limit;
END
$function$;

-- guarded function: get_post_group_candidates
CREATE OR REPLACE FUNCTION public.get_post_group_candidates(p_post_id uuid)
  RETURNS TABLE(
    group_thread_id uuid,
    user_id uuid,
    handle text,
    in_group boolean,
    blocked_by_me boolean)
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO 'public',
  'extensions',
  'pg_temp'
  AS $function$
DECLARE
  v_uid uuid := auth.uid();
  v_author uuid;
  v_group uuid;
BEGIN
  PERFORM
    public._assert_account_active();
  IF v_uid IS NULL THEN
    RAISE EXCEPTION 'not_authenticated'
      USING ERRCODE = '28000';
  END IF;
  SELECT
    p.author_id
  INTO
    v_author
  FROM
    public.posts p
  WHERE
    p.id = p_post_id;
  IF v_author IS NULL THEN
    RAISE EXCEPTION 'post_unavailable'
      USING ERRCODE = 'P0001';
  END IF;
  IF v_author <> v_uid THEN
    RAISE EXCEPTION 'forbidden'
      USING ERRCODE = '42501';
  END IF;
  SELECT
    t.id
  INTO
    v_group
  FROM
    public.threads t
  WHERE
    t.kind = 'group'
    AND t.post_id = p_post_id;

  RETURN QUERY
  SELECT
    v_group AS group_thread_id,
    c.user_id,
    pr.handle,
(v_group IS NOT NULL
      AND EXISTS (
        SELECT
          1
        FROM
          public.thread_participants gp
        WHERE
          gp.thread_id = v_group
          AND gp.user_id = c.user_id
          AND gp.left_at IS NULL)) AS in_group,
    EXISTS (
      SELECT
        1
      FROM
        public.blocks b
      WHERE
        b.ended_at IS NULL
        AND b.performer_id = v_uid
        AND b.target_id = c.user_id) AS blocked_by_me
  FROM ( SELECT DISTINCT
      other.user_id
    FROM
      public.threads t
      JOIN public.thread_participants me ON me.thread_id = t.id
        AND me.user_id = v_uid
        AND me.left_at IS NULL
      JOIN public.thread_participants other ON other.thread_id = t.id
        AND other.user_id <> v_uid
        AND other.left_at IS NULL
    WHERE
      t.kind = 'direct'
      AND t.post_id = p_post_id
      AND EXISTS (
        SELECT
          1
        FROM
          public.messages m
        WHERE
          m.thread_id = t.id
          AND m.sender_id = other.user_id)) c
  JOIN public.profiles pr ON pr.id = c.user_id
WHERE ((v_group IS NOT NULL
    AND EXISTS (
      SELECT
        1
      FROM
        public.thread_participants gp
      WHERE
        gp.thread_id = v_group
        AND gp.user_id = c.user_id
        AND gp.left_at IS NULL))
    OR NOT public._is_blocked_pair(v_uid, c.user_id))
AND NOT EXISTS (
  SELECT
    1
  FROM
    public.thread_participants lp
  WHERE
    lp.thread_id = v_group
    AND lp.user_id = c.user_id
    AND lp.left_at IS NOT NULL
    AND lp.left_reason = 'left')
ORDER BY
  pr.handle,
  c.user_id;
END
$function$;

-- guarded function: get_thread
CREATE OR REPLACE FUNCTION public.get_thread(p_thread_id uuid)
  RETURNS TABLE(
    thread_id uuid,
    post_id uuid,
    post_excerpt text,
    other_handle text,
    other_user_id uuid,
    kind text,
    member_count integer,
    members jsonb,
    is_owner boolean,
    can_add_to_group boolean,
    post_unavailable boolean,
    composer_blocked boolean,
    outgoing_block_active boolean,
    incoming_blocker_handle text,
    my_status text,
    chat_closed boolean,
    you_closed boolean,
    other_closed boolean,
    participant_handles jsonb,
    post_moderation_hidden boolean)
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO 'public',
  'extensions',
  'pg_temp'
  AS $function$
DECLARE
  v_uid uuid := auth.uid();
  t public.threads;
  v_other uuid;
  v_owner uuid;
  v_other_handle text;
  v_post_author uuid;
  v_post_unavailable boolean := FALSE;
  v_post_moderation_hidden boolean := FALSE;
  v_composer_blocked boolean := FALSE;
  v_outgoing_block_active boolean := FALSE;
  v_incoming_blocker_handle text;
  v_my_left_at timestamptz;
  v_my_left_reason text;
  v_my_closed_at timestamptz;
  v_my_status text := 'active';
  v_chat_closed boolean := FALSE;
  v_you_closed boolean := FALSE;
  v_other_closed boolean := FALSE;
BEGIN
  PERFORM
    public._assert_account_active();
  IF v_uid IS NULL THEN
    RAISE EXCEPTION 'not_authenticated'
      USING ERRCODE = '28000';
  END IF;
  SELECT
    *
  INTO
    t
  FROM
    public.threads
  WHERE
    id = p_thread_id;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'thread_not_found'
      USING ERRCODE = 'P0002';
  END IF;
  IF NOT public._can_read_thread(p_thread_id) THEN
    RAISE EXCEPTION 'forbidden'
      USING ERRCODE = '42501';
  END IF;
  SELECT
    tp.left_at,
    tp.left_reason,
    tp.closed_at
  INTO
    v_my_left_at,
    v_my_left_reason,
    v_my_closed_at
  FROM
    public.thread_participants tp
  WHERE
    tp.thread_id = t.id
    AND tp.user_id = v_uid;
  IF t.kind = 'direct' THEN
    SELECT
      tp.user_id
    INTO
      v_other
    FROM
      public.thread_participants tp
    WHERE
      tp.thread_id = t.id
      AND tp.user_id <> v_uid
      AND tp.left_at IS NULL
    LIMIT 1;
    IF v_other IS NOT NULL AND EXISTS (
      SELECT
        1
      FROM
        public.messages m
      WHERE
        m.thread_id = t.id AND m.sender_id = v_other) THEN
      SELECT
        pr.handle
      INTO
        v_other_handle
      FROM
        public.profiles pr
      WHERE
        pr.id = v_other;
    END IF;
    v_you_closed := v_my_closed_at IS NOT NULL;
    SELECT
      EXISTS (
        SELECT
          1
        FROM
          public.thread_participants tp
        WHERE
          tp.thread_id = t.id
          AND tp.user_id <> v_uid
          AND tp.left_at IS NULL
          AND tp.closed_at IS NOT NULL)
    INTO
      v_other_closed;
    v_chat_closed := v_you_closed
      OR v_other_closed;
    v_outgoing_block_active := EXISTS (
      SELECT
        1
      FROM
        public.blocks b
      WHERE
        b.ended_at IS NULL
        AND b.performer_id = v_uid
        AND b.target_id = v_other);
    v_composer_blocked := v_outgoing_block_active
      OR EXISTS (
        SELECT
          1
        FROM
          public.blocks b
        WHERE
          b.ended_at IS NULL
          AND b.performer_id = v_other
          AND b.target_id = v_uid);
    IF EXISTS (
      SELECT
        1
      FROM
        public.blocks b
      WHERE
        b.ended_at IS NULL
        AND b.performer_id = v_other
        AND b.target_id = v_uid) THEN
    v_incoming_blocker_handle := v_other_handle;
  END IF;
ELSE
  IF v_my_left_at IS NOT NULL AND v_my_left_reason = 'left' THEN
    v_my_status := 'left';
  END IF;
  v_chat_closed := t.closed_at IS NOT NULL;
  SELECT
    tp.user_id
  INTO
    v_owner
  FROM
    public.thread_participants tp
  WHERE
    tp.thread_id = t.id
    AND tp.role = 'owner'
    AND tp.left_at IS NULL
  LIMIT 1;
  v_composer_blocked := v_owner IS NOT NULL
    AND EXISTS (
      SELECT
        1
      FROM
        public.blocks b
      WHERE
        b.ended_at IS NULL
        AND b.performer_id = v_owner
        AND b.target_id = v_uid);
  IF v_composer_blocked THEN
    SELECT
      pr.handle
    INTO
      v_incoming_blocker_handle
    FROM
      public.profiles pr
    WHERE
      pr.id = v_owner;
  END IF;
END IF;
  IF t.post_id IS NOT NULL THEN
    SELECT
      p.author_id,
      EXISTS (
        SELECT
          1
        FROM
          public.post_moderation_state pms
        WHERE
          pms.post_id = p.id)
    INTO
      v_post_author,
      v_post_moderation_hidden
    FROM
      public.posts p
    WHERE
      p.id = t.post_id;
    v_post_unavailable :=(v_post_author IS NOT NULL
      AND public._is_blocked_pair(v_uid, v_post_author))
      OR v_post_moderation_hidden;
  END IF;

  RETURN QUERY
  SELECT
    t.id,
    t.post_id,
    CASE WHEN v_post_unavailable THEN
      NULL
    ELSE
      (
        SELECT
        LEFT (p.text,
          80)
      FROM
        public.posts p
      WHERE
        p.id = t.post_id)
    END,
    CASE WHEN t.kind = 'direct' THEN
      v_other_handle
    ELSE
      NULL
    END,
    CASE WHEN t.kind = 'direct'
      AND v_other_handle IS NOT NULL THEN
      v_other
    ELSE
      NULL
    END,
    t.kind::text,
(
      SELECT
        count(*)::int
      FROM
        public.thread_participants tp
      WHERE
        tp.thread_id = t.id
        AND ((v_my_status = 'active'
            AND tp.left_at IS NULL)
          OR (v_my_status = 'left'
            AND tp.joined_at <= v_my_left_at
            AND (tp.left_at IS NULL
              OR tp.left_at > v_my_left_at)))),
    CASE WHEN t.kind = 'group' THEN
      COALESCE((
        SELECT
          jsonb_agg(jsonb_build_object('user_id', tp.user_id, 'handle', COALESCE(pr.handle, 'someone'), 'role', tp.role, 'blocked', EXISTS (
              SELECT
                1
              FROM public.blocks b
              WHERE
                b.ended_at IS NULL
                AND b.performer_id = v_owner
                AND b.target_id = tp.user_id))
        ORDER BY CASE WHEN tp.role = 'owner' THEN
            0
          ELSE
            1
          END, COALESCE(pr.handle, 'someone'), tp.user_id)
        FROM public.thread_participants tp
      LEFT JOIN public.profiles pr ON pr.id = tp.user_id
      WHERE
        tp.thread_id = t.id
        AND ((v_my_status = 'active'
          AND tp.left_at IS NULL)
        OR (v_my_status = 'left'
          AND tp.joined_at <= v_my_left_at
          AND (tp.left_at IS NULL
            OR tp.left_at > v_my_left_at)))), '[]'::jsonb)
    ELSE
      '[]'::jsonb
    END,
    EXISTS (
      SELECT
        1
      FROM
        public.thread_participants tp
      WHERE
        tp.thread_id = t.id
        AND tp.user_id = v_uid
        AND tp.role = 'owner'
        AND tp.left_at IS NULL),
      CASE WHEN t.kind = 'direct'
        AND v_other IS NOT NULL
        AND EXISTS (
          SELECT
            1
          FROM
            public.posts p
          WHERE
            p.id = t.post_id
            AND p.author_id = v_uid
            AND p.status = 'open'
            AND p.expires_at > now()
            AND NOT EXISTS (
              SELECT
                1
              FROM
                public.post_moderation_state pms
              WHERE
                pms.post_id = p.id))
            AND EXISTS (
              SELECT
                1
              FROM
                public.messages m
              WHERE
                m.thread_id = t.id
                AND m.sender_id = v_other)
              AND NOT EXISTS (
                SELECT
                  1
                FROM
                  public.threads g
                  JOIN public.thread_participants gp ON gp.thread_id = g.id
                    AND gp.left_at IS NULL
                WHERE
                  g.kind = 'group'
                  AND g.post_id = t.post_id
                  AND gp.user_id = v_other)
                AND NOT EXISTS (
                  SELECT
                    1
                  FROM
                    public.threads g
                    JOIN public.thread_participants gp ON gp.thread_id = g.id
                  WHERE
                    g.kind = 'group'
                    AND g.post_id = t.post_id
                    AND gp.user_id = v_other
                    AND gp.left_at IS NOT NULL
                    AND gp.left_reason = 'left')
                  AND NOT public._is_blocked_pair(v_uid, v_other) THEN
        TRUE
      ELSE
        FALSE
      END,
      v_post_unavailable,
      v_composer_blocked,
      v_outgoing_block_active,
      v_incoming_blocker_handle,
      v_my_status,
      v_chat_closed,
      v_you_closed,
      v_other_closed,
      COALESCE((
        SELECT
          jsonb_object_agg(tp.user_id, COALESCE(pr.handle, 'someone'))
      FROM public.thread_participants tp
    LEFT JOIN public.profiles pr ON pr.id = tp.user_id
  WHERE
    tp.thread_id = t.id), '{}'::jsonb), v_post_moderation_hidden;
END
$function$;

-- guarded function: get_thread_messages
CREATE OR REPLACE FUNCTION public.get_thread_messages(p_thread_id uuid)
  RETURNS TABLE(
    id uuid,
    thread_id uuid,
    sender_id uuid,
    body text,
    created_at timestamp with time zone,
    moderation_hidden boolean)
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO 'public',
  'extensions',
  'pg_temp'
  AS $function$
DECLARE
  v_uid uuid := auth.uid();
BEGIN
  PERFORM
    public._assert_account_active();
  IF v_uid IS NULL THEN
    RAISE EXCEPTION 'not_authenticated'
      USING ERRCODE = '28000';
  END IF;
  RETURN QUERY
  SELECT
    m.id,
    m.thread_id,
    m.sender_id,
    CASE WHEN mms.message_id IS NOT NULL THEN
      NULL
    ELSE
      m.body
    END,
    m.created_at,
(mms.message_id IS NOT NULL)
  FROM
    public.messages m
    LEFT JOIN public.message_moderation_state mms ON mms.message_id = m.id
  WHERE
    m.thread_id = p_thread_id
    AND public._is_message_visible_to(v_uid, m.thread_id, m.created_at)
  ORDER BY
    m.created_at ASC,
    m.id ASC
  LIMIT 200;
END
$function$;

-- guarded function: leave_group
CREATE OR REPLACE FUNCTION public.leave_group(p_thread_id uuid)
  RETURNS void
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO 'public', 'extensions', 'pg_temp'
  AS $function$
DECLARE
  v_uid uuid := auth.uid();
  v_kind public.thread_kind;
  v_role text;
  v_left_at timestamptz;
  v_left_reason text;
BEGIN
  PERFORM
    public._assert_account_active();
  IF v_uid IS NULL THEN
    RAISE EXCEPTION 'not_authenticated'
      USING ERRCODE = '28000';
  END IF;
  SELECT
    t.kind
  INTO
    v_kind
  FROM
    public.threads t
  WHERE
    t.id = p_thread_id;
  IF v_kind IS NULL OR v_kind <> 'group' THEN
    RAISE EXCEPTION 'thread_not_found'
      USING ERRCODE = 'P0002';
  END IF;
  SELECT
    tp.role,
    tp.left_at,
    tp.left_reason
  INTO
    v_role,
    v_left_at,
    v_left_reason
  FROM
    public.thread_participants tp
  WHERE
    tp.thread_id = p_thread_id
    AND tp.user_id = v_uid;
  IF v_role IS NULL THEN
    RAISE EXCEPTION 'forbidden'
      USING ERRCODE = '42501';
  END IF;
  IF v_left_at IS NOT NULL THEN
    IF v_left_reason = 'left' THEN
      RETURN;
    END IF;
    RAISE EXCEPTION 'forbidden'
      USING ERRCODE = '42501';
  END IF;
  IF v_role = 'owner' THEN
    RAISE EXCEPTION 'owner_cannot_leave'
      USING ERRCODE = '22023';
  END IF;
  UPDATE
    public.thread_participants tp
  SET
    left_at = now(),
    left_reason = 'left'
  WHERE
    tp.thread_id = p_thread_id
    AND tp.user_id = v_uid
    AND tp.left_at IS NULL;
END
$function$;

-- guarded function: mark_thread_read
CREATE OR REPLACE FUNCTION public.mark_thread_read(p_thread_id uuid)
  RETURNS void
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO 'public', 'extensions', 'pg_temp'
  AS $function$
DECLARE
  v_uid uuid := auth.uid();
  v_left_reason text;
BEGIN
  PERFORM
    public._assert_account_active();
  IF v_uid IS NULL THEN
    RAISE EXCEPTION 'not_authenticated'
      USING ERRCODE = '28000';
  END IF;
  UPDATE
    public.thread_participants tp
  SET
    last_read_at = now()
  WHERE
    tp.thread_id = p_thread_id
    AND tp.user_id = v_uid
    AND tp.left_at IS NULL;
  IF FOUND THEN
    RETURN;
  END IF;
  SELECT
    tp.left_reason
  INTO
    v_left_reason
  FROM
    public.thread_participants tp
  WHERE
    tp.thread_id = p_thread_id
    AND tp.user_id = v_uid;
  IF v_left_reason = 'left' THEN
    RETURN;
  END IF;
  RAISE EXCEPTION 'forbidden'
    USING ERRCODE = '42501';
END
$function$;

-- guarded function: moderator_resolve_report_cycle
CREATE OR REPLACE FUNCTION public.moderator_resolve_report_cycle(p_cycle_id uuid, p_outcome text)
  RETURNS void
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO 'public', 'extensions', 'pg_temp'
  AS $function$
DECLARE
  v_uid uuid := auth.uid();
  v_post_id uuid;
  v_message_id uuid;
  v_locked uuid;
  v_cycle public.report_cycles;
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
  VALUES ('resolve_cycle', v_uid, p_cycle_id, v_post_id, p_outcome, jsonb_build_object('status', 'closed', 'resolution', p_outcome));
END
$function$;

-- guarded function: moderator_set_message_hidden
CREATE OR REPLACE FUNCTION public.moderator_set_message_hidden(p_message_id uuid, p_hidden boolean)
  RETURNS void
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO 'public', 'extensions', 'pg_temp'
  AS $function$
DECLARE
  v_uid uuid := auth.uid();
  v_locked uuid;
  v_is_hidden boolean;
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
    m.id
  INTO
    v_locked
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
      VALUES ('hide_message', v_uid, NULL, NULL, p_message_id, NULL, jsonb_build_object('moderation_hidden', TRUE));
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
$function$;

-- guarded function: moderator_set_post_hidden
CREATE OR REPLACE FUNCTION public.moderator_set_post_hidden(p_post_id uuid, p_hidden boolean)
  RETURNS void
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO 'public', 'extensions', 'pg_temp'
  AS $function$
DECLARE
  v_uid uuid := auth.uid();
  v_locked uuid;
  v_is_hidden boolean;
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
    p.id
  INTO
    v_locked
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
      VALUES ('hide_post', v_uid, NULL, p_post_id, NULL, jsonb_build_object('moderation_hidden', TRUE));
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
$function$;

-- guarded function: rejoin_group
CREATE OR REPLACE FUNCTION public.rejoin_group(p_thread_id uuid)
  RETURNS void
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO 'public', 'extensions', 'pg_temp'
  AS $function$
DECLARE
  v_uid uuid := auth.uid();
  v_kind public.thread_kind;
  v_left_at timestamptz;
  v_left_reason text;
  v_owner uuid;
BEGIN
  PERFORM
    public._assert_account_active();
  IF v_uid IS NULL THEN
    RAISE EXCEPTION 'not_authenticated'
      USING ERRCODE = '28000';
  END IF;
  SELECT
    t.kind
  INTO
    v_kind
  FROM
    public.threads t
  WHERE
    t.id = p_thread_id;
  IF v_kind IS NULL OR v_kind <> 'group' THEN
    RAISE EXCEPTION 'thread_not_found'
      USING ERRCODE = 'P0002';
  END IF;
  SELECT
    tp.left_at,
    tp.left_reason
  INTO
    v_left_at,
    v_left_reason
  FROM
    public.thread_participants tp
  WHERE
    tp.thread_id = p_thread_id
    AND tp.user_id = v_uid;
  IF v_left_at IS NULL AND v_left_reason IS NULL THEN
    IF EXISTS (
      SELECT
        1
      FROM
        public.thread_participants tp
      WHERE
        tp.thread_id = p_thread_id
        AND tp.user_id = v_uid) THEN
    RETURN;
  END IF;
  RAISE EXCEPTION 'forbidden'
    USING ERRCODE = '42501';
END IF;
  IF v_left_reason <> 'left' THEN
    RAISE EXCEPTION 'forbidden'
      USING ERRCODE = '42501';
  END IF;
  SELECT
    tp.user_id
  INTO
    v_owner
  FROM
    public.thread_participants tp
  WHERE
    tp.thread_id = p_thread_id
    AND tp.role = 'owner'
    AND tp.left_at IS NULL
  LIMIT 1;
  IF v_owner IS NOT NULL AND public._is_blocked_pair(v_uid, v_owner) THEN
    RAISE EXCEPTION 'rejoin_blocked'
      USING ERRCODE = 'P0001';
  END IF;
  UPDATE
    public.thread_participants tp
  SET
    left_at = NULL,
    left_reason = NULL,
    joined_at = now()
  WHERE
    tp.thread_id = p_thread_id
    AND tp.user_id = v_uid
    AND tp.left_reason = 'left';
END
$function$;

-- guarded function: reopen_thread
CREATE OR REPLACE FUNCTION public.reopen_thread(p_thread_id uuid)
  RETURNS void
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO 'public', 'extensions', 'pg_temp'
  AS $function$
DECLARE
  v_uid uuid := auth.uid();
  v_kind public.thread_kind;
BEGIN
  PERFORM
    public._assert_account_active();
  IF v_uid IS NULL THEN
    RAISE EXCEPTION 'not_authenticated'
      USING ERRCODE = '28000';
  END IF;
  SELECT
    t.kind
  INTO
    v_kind
  FROM
    public.threads t
  WHERE
    t.id = p_thread_id;
  IF v_kind IS NULL THEN
    RAISE EXCEPTION 'thread_not_found'
      USING ERRCODE = 'P0002';
  END IF;
  IF v_kind = 'direct' THEN
    UPDATE
      public.thread_participants tp
    SET
      closed_at = NULL
    WHERE
      tp.thread_id = p_thread_id
      AND tp.user_id = v_uid
      AND tp.left_at IS NULL;
    IF NOT FOUND THEN
      RAISE EXCEPTION 'forbidden'
        USING ERRCODE = '42501';
    END IF;
  ELSE
    UPDATE
      public.threads t
    SET
      closed_at = NULL
    WHERE
      t.id = p_thread_id
      AND EXISTS (
        SELECT
          1
        FROM
          public.thread_participants tp
        WHERE
          tp.thread_id = t.id
          AND tp.user_id = v_uid
          AND tp.role = 'owner'
          AND tp.left_at IS NULL);
    IF NOT FOUND THEN
      RAISE EXCEPTION 'forbidden'
        USING ERRCODE = '42501';
    END IF;
  END IF;
END
$function$;

-- guarded function: report_message
CREATE OR REPLACE FUNCTION public.report_message(p_message_id uuid, p_reason_code text, p_details text)
  RETURNS void
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO 'public', 'extensions', 'pg_temp'
  AS $function$
DECLARE
  v_uid uuid := auth.uid();
  v_message public.messages;
  v_details text;
  v_cycle uuid;
BEGIN
  PERFORM
    public._assert_account_active();
  IF v_uid IS NULL THEN
    RAISE EXCEPTION 'not_authenticated'
      USING ERRCODE = '28000';
  END IF;
  IF p_reason_code IS NULL OR p_reason_code NOT IN ('spam', 'harassment', 'hate', 'violence', 'sexual_content', 'other') THEN
    RAISE EXCEPTION 'invalid_reason'
      USING ERRCODE = '22023';
  END IF;
  IF p_details IS NOT NULL THEN
    v_details := NULLIF(btrim(p_details), '');
  END IF;
  IF v_details IS NOT NULL AND char_length(v_details) > 500 THEN
    RAISE EXCEPTION 'invalid_details'
      USING ERRCODE = '22023';
  END IF;
  SELECT
    *
  INTO
    v_message
  FROM
    public.messages m
  WHERE
    m.id = p_message_id
  FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'message_unavailable'
      USING ERRCODE = 'P0001';
  END IF;
  IF v_message.sender_id = v_uid OR NOT public._is_message_visible_to(v_uid, v_message.thread_id, v_message.created_at) OR EXISTS (
    SELECT
      1
    FROM
      public.message_moderation_state mms
    WHERE
      mms.message_id = p_message_id) THEN
    RAISE EXCEPTION 'message_unavailable'
      USING ERRCODE = 'P0001';
  END IF;
  SELECT
    rc.id
  INTO
    v_cycle
  FROM
    public.report_cycles rc
  WHERE
    rc.message_id = p_message_id
    AND rc.closed_at IS NULL
  LIMIT 1
  FOR UPDATE;
  IF v_cycle IS NULL THEN
    INSERT INTO public.report_cycles(message_id)
      VALUES (p_message_id)
    ON CONFLICT (message_id)
  WHERE
    closed_at IS NULL
    AND message_id IS NOT NULL
      DO NOTHING;
    SELECT
      rc.id
    INTO
      v_cycle
    FROM
      public.report_cycles rc
    WHERE
      rc.message_id = p_message_id
      AND rc.closed_at IS NULL
    LIMIT 1
    FOR UPDATE;
  END IF;
  IF v_cycle IS NULL THEN
    RAISE EXCEPTION 'report_cycle_unavailable'
      USING ERRCODE = 'P0001';
  END IF;
  INSERT INTO public.reports(cycle_id, reporter_id, reason_code, details)
    VALUES (v_cycle, v_uid, p_reason_code, v_details)
  ON CONFLICT (cycle_id, reporter_id)
    DO NOTHING;
END
$function$;

-- guarded function: report_post
CREATE OR REPLACE FUNCTION public.report_post(p_post_id uuid, p_reason_code text, p_details text)
  RETURNS void
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO 'public', 'extensions', 'pg_temp'
  AS $function$
DECLARE
  v_uid uuid := auth.uid();
  v_post public.posts;
  v_details text;
  v_cycle uuid;
BEGIN
  PERFORM
    public._assert_account_active();
  IF v_uid IS NULL THEN
    RAISE EXCEPTION 'not_authenticated'
      USING ERRCODE = '28000';
  END IF;
  IF p_reason_code IS NULL OR p_reason_code NOT IN ('spam', 'harassment', 'hate', 'violence', 'sexual_content', 'other') THEN
    RAISE EXCEPTION 'invalid_reason'
      USING ERRCODE = '22023';
  END IF;
  IF p_details IS NOT NULL THEN
    v_details := NULLIF(btrim(p_details), '');
  END IF;
  IF v_details IS NOT NULL AND char_length(v_details) > 500 THEN
    RAISE EXCEPTION 'invalid_details'
      USING ERRCODE = '22023';
  END IF;
  SELECT
    *
  INTO
    v_post
  FROM
    public.posts p
  WHERE
    p.id = p_post_id
  FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'post_unavailable'
      USING ERRCODE = 'P0001';
  END IF;
  IF v_post.status <> 'open' OR v_post.expires_at <= now() OR v_post.author_id = v_uid OR public._is_blocked_pair(v_uid, v_post.author_id) OR EXISTS (
    SELECT
      1
    FROM
      public.post_moderation_state pms
    WHERE
      pms.post_id = p_post_id) THEN
    RAISE EXCEPTION 'post_unavailable'
      USING ERRCODE = 'P0001';
  END IF;
  IF p_reason_code = 'sexual_content' AND v_post.nsfw THEN
    RAISE EXCEPTION 'invalid_reason'
      USING ERRCODE = '22023';
  END IF;
  SELECT
    rc.id
  INTO
    v_cycle
  FROM
    public.report_cycles rc
  WHERE
    rc.post_id = p_post_id
    AND rc.closed_at IS NULL
  LIMIT 1
  FOR UPDATE;
  IF v_cycle IS NULL THEN
    INSERT INTO public.report_cycles(post_id)
      VALUES (p_post_id)
    ON CONFLICT (post_id)
  WHERE
    closed_at IS NULL
    AND post_id IS NOT NULL
      DO NOTHING;
    SELECT
      rc.id
    INTO
      v_cycle
    FROM
      public.report_cycles rc
    WHERE
      rc.post_id = p_post_id
      AND rc.closed_at IS NULL
    LIMIT 1
    FOR UPDATE;
  END IF;
  IF v_cycle IS NULL THEN
    RAISE EXCEPTION 'report_cycle_unavailable'
      USING ERRCODE = 'P0001';
  END IF;
  INSERT INTO public.reports(cycle_id, reporter_id, reason_code, details)
    VALUES (v_cycle, v_uid, p_reason_code, v_details)
  ON CONFLICT (cycle_id, reporter_id)
    DO NOTHING;
END
$function$;

-- guarded function: save_push_subscription
CREATE OR REPLACE FUNCTION public.save_push_subscription(p_endpoint text, p_p256dh text, p_auth text, p_platform text DEFAULT 'web'::text)
  RETURNS void
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO 'public', 'extensions', 'pg_temp'
  AS $function$
DECLARE
  v_uid uuid := auth.uid();
BEGIN
  PERFORM
    public._assert_account_active();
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
$function$;

-- guarded function: set_my_locale
CREATE OR REPLACE FUNCTION public.set_my_locale(p_locale text)
  RETURNS void
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO 'public', 'extensions', 'pg_temp'
  AS $function$
DECLARE
  v_uid uuid := auth.uid();
  v_locale text := btrim(p_locale);
BEGIN
  PERFORM
    public._assert_account_active();
  IF v_uid IS NULL THEN
    RAISE EXCEPTION 'not_authenticated'
      USING ERRCODE = '28000';
  END IF;
  IF v_locale = '' THEN
    v_locale := NULL;
  END IF;
  IF v_locale IS NOT NULL AND v_locale !~ '^[a-z]{2,3}(-[A-Za-z0-9]+)*$' THEN
    RAISE EXCEPTION 'invalid_locale'
      USING ERRCODE = '22023';
  END IF;
  UPDATE
    public.profiles
  SET
    locale = v_locale,
    updated_at = now()
  WHERE
    id = v_uid;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'profile_required'
      USING ERRCODE = '22023';
  END IF;
END
$function$;

-- guarded function: set_post_nsfw
CREATE OR REPLACE FUNCTION public.set_post_nsfw(p_post_id uuid, p_nsfw boolean)
  RETURNS void
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO 'public', 'extensions', 'pg_temp'
  AS $function$
DECLARE
  v_uid uuid := auth.uid();
BEGIN
  PERFORM
    public._assert_account_active();
  IF v_uid IS NULL THEN
    RAISE EXCEPTION 'not_authenticated'
      USING ERRCODE = '28000';
  END IF;
  IF p_nsfw IS NULL THEN
    RAISE EXCEPTION 'invalid_nsfw'
      USING ERRCODE = '22023';
  END IF;
  UPDATE
    public.posts
  SET
    nsfw = p_nsfw
  WHERE
    id = p_post_id
    AND author_id = v_uid
    AND NOT EXISTS (
      SELECT
        1
      FROM
        public.post_moderation_state pms
      WHERE
        pms.post_id = p_post_id);
  IF NOT FOUND THEN
    RAISE EXCEPTION 'not_editable'
      USING ERRCODE = 'P0001';
  END IF;
END
$function$;

-- guarded function: start_chat
CREATE OR REPLACE FUNCTION public.start_chat(p_post_id uuid)
  RETURNS uuid
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO 'public', 'extensions', 'pg_temp'
  AS $function$
DECLARE
  v_uid uuid := auth.uid();
  v_post public.posts;
  v_has boolean;
  v_key text;
  v_id uuid;
BEGIN
  PERFORM
    public._assert_account_active();
  IF v_uid IS NULL THEN
    RAISE EXCEPTION 'not_authenticated'
      USING ERRCODE = '28000';
  END IF;
  SELECT
    *
  INTO
    v_post
  FROM
    public.posts
  WHERE
    id = p_post_id
  FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'post_unavailable'
      USING ERRCODE = 'P0001';
  END IF;
  IF v_post.status <> 'open' OR v_post.expires_at <= now() OR EXISTS (
    SELECT
      1
    FROM
      public.post_moderation_state pms
    WHERE
      pms.post_id = p_post_id) THEN
    RAISE EXCEPTION 'post_unavailable'
      USING ERRCODE = 'P0001';
  END IF;
  IF v_post.author_id = v_uid THEN
    RAISE EXCEPTION 'own_post'
      USING ERRCODE = 'P0001';
  END IF;
  IF public._is_blocked_pair(v_uid, v_post.author_id) THEN
    RAISE EXCEPTION 'post_unavailable'
      USING ERRCODE = 'P0001';
  END IF;
  SELECT
    EXISTS (
      SELECT
        1
      FROM
        public.swipes s
      WHERE
        s.user_id = v_uid
        AND s.post_id = p_post_id
        AND s.direction = 'interested')
  INTO
    v_has;
  IF NOT v_has THEN
    RAISE EXCEPTION 'not_interested'
      USING ERRCODE = 'P0001';
  END IF;
  IF v_uid < v_post.author_id THEN
    v_key := v_uid::text || ':' || v_post.author_id::text;
  ELSE
    v_key := v_post.author_id::text || ':' || v_uid::text;
  END IF;
  INSERT INTO public.threads(post_id, kind, created_by, direct_key)
    VALUES (p_post_id, 'direct', v_uid, v_key)
  ON CONFLICT (post_id, direct_key)
WHERE
  kind = 'direct'
    DO UPDATE SET
      post_id = EXCLUDED.post_id
    RETURNING
      id
    INTO
      v_id;
  INSERT INTO public.thread_participants(thread_id, user_id, role)
  VALUES
    (v_id, v_uid, 'member'),
(v_id, v_post.author_id, 'member')
  ON CONFLICT (thread_id, user_id)
    DO UPDATE SET
      left_at = NULL,
      left_reason = NULL,
      joined_at = now(),
      last_read_at = NULL
    WHERE
      thread_participants.left_at IS NOT NULL;
  RETURN v_id;
END
$function$;

-- guarded function: swipe_post
CREATE OR REPLACE FUNCTION public.swipe_post(p_post_id uuid, p_direction swipe_direction)
  RETURNS void
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO 'public', 'extensions', 'pg_temp'
  AS $function$
DECLARE
  v_uid uuid := auth.uid();
  v_post public.posts;
BEGIN
  PERFORM
    public._assert_account_active();
  IF v_uid IS NULL THEN
    RAISE EXCEPTION 'not_authenticated'
      USING ERRCODE = '28000';
  END IF;
  SELECT
    *
  INTO
    v_post
  FROM
    public.posts
  WHERE
    id = p_post_id
  FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'post_unavailable'
      USING ERRCODE = 'P0001';
  END IF;
  IF v_post.author_id = v_uid THEN
    RAISE EXCEPTION 'own_post'
      USING ERRCODE = 'P0001';
  END IF;
  IF v_post.status <> 'open' OR v_post.expires_at <= now() OR EXISTS (
    SELECT
      1
    FROM
      public.post_moderation_state pms
    WHERE
      pms.post_id = p_post_id) THEN
    RAISE EXCEPTION 'post_unavailable'
      USING ERRCODE = 'P0001';
  END IF;
  IF public._is_blocked_pair(v_uid, v_post.author_id) THEN
    RAISE EXCEPTION 'post_unavailable'
      USING ERRCODE = 'P0001';
  END IF;

  INSERT INTO public.swipes(user_id, post_id, direction)
    VALUES (v_uid, p_post_id, p_direction)
  ON CONFLICT (user_id, post_id)
    DO NOTHING;
END
$function$;

-- guarded function: sync_post_group_members
CREATE OR REPLACE FUNCTION public.sync_post_group_members(p_post_id uuid, p_user_ids uuid[] DEFAULT NULL::UUID[])
  RETURNS uuid
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO 'public', 'extensions', 'pg_temp'
  AS $function$
DECLARE
  v_uid uuid := auth.uid();
  v_post public.posts;
  v_thread uuid;
  v_targets uuid[];
  v_target uuid;
  v_additions uuid[];
  v_existing uuid[];
  v_left_reason text;
  v_post_hidden boolean;
BEGIN
  PERFORM
    public._assert_account_active();
  IF v_uid IS NULL THEN
    RAISE EXCEPTION 'not_authenticated'
      USING ERRCODE = '28000';
  END IF;
  SELECT
    *
  INTO
    v_post
  FROM
    public.posts
  WHERE
    id = p_post_id
  FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'post_unavailable'
      USING ERRCODE = 'P0001';
  END IF;
  IF v_post.author_id <> v_uid THEN
    RAISE EXCEPTION 'forbidden'
      USING ERRCODE = '42501';
  END IF;
  SELECT
    EXISTS (
      SELECT
        1
      FROM
        public.post_moderation_state pms
      WHERE
        pms.post_id = p_post_id)
  INTO
    v_post_hidden;

  IF p_user_ids IS NULL THEN
    v_targets := ARRAY[]::uuid[];
  ELSE
    FOREACH v_target IN ARRAY p_user_ids LOOP
      IF v_target IS NULL OR v_target = v_uid THEN
        RAISE EXCEPTION 'invalid_group_member'
          USING ERRCODE = '22023';
      END IF;
    END LOOP;
    SELECT
      COALESCE(array_agg(DISTINCT x), ARRAY[]::uuid[])
    INTO
      v_targets
    FROM
      unnest(p_user_ids) AS x;
  END IF;

  IF COALESCE(array_length(v_targets, 1), 0) > 20 THEN
    RAISE EXCEPTION 'group_too_large'
      USING ERRCODE = '22023';
  END IF;

  SELECT
    t.id
  INTO
    v_thread
  FROM
    public.threads t
  WHERE
    t.kind = 'group'
    AND t.post_id = p_post_id
  FOR UPDATE;

  IF v_thread IS NOT NULL THEN
    SELECT
      COALESCE(array_agg(tp.user_id), ARRAY[]::uuid[])
    INTO
      v_existing
    FROM
      public.thread_participants tp
    WHERE
      tp.thread_id = v_thread
      AND tp.left_at IS NULL;
  ELSE
    v_existing := ARRAY[]::uuid[];
  END IF;

  FOREACH v_target IN ARRAY v_targets LOOP
    IF NOT EXISTS (
      SELECT
        1
      FROM
        public.threads t
        JOIN public.thread_participants me ON me.thread_id = t.id
          AND me.user_id = v_uid
          AND me.left_at IS NULL
        JOIN public.thread_participants other ON other.thread_id = t.id
          AND other.user_id = v_target
          AND other.left_at IS NULL
      WHERE
        t.kind = 'direct'
        AND t.post_id = p_post_id
        AND EXISTS (
          SELECT
            1
          FROM
            public.messages m
          WHERE
            m.thread_id = t.id
            AND m.sender_id = v_target)) THEN
      RAISE EXCEPTION 'invalid_group_member'
      USING ERRCODE = '22023';
  END IF;
  IF v_thread IS NOT NULL THEN
    SELECT
      tp.left_reason
    INTO
      v_left_reason
    FROM
      public.thread_participants tp
    WHERE
      tp.thread_id = v_thread
      AND tp.user_id = v_target;
    IF v_left_reason = 'left' THEN
      RAISE EXCEPTION 'member_left'
        USING ERRCODE = '22023';
    END IF;
  END IF;
  IF NOT (v_target = ANY (v_existing)) AND public._is_blocked_pair(v_uid, v_target) THEN
    RAISE EXCEPTION 'invalid_group_member'
      USING ERRCODE = '22023';
  END IF;
END LOOP;

  IF v_thread IS NULL THEN
    IF COALESCE(array_length(v_targets, 1), 0) = 0 THEN
      RETURN NULL;
    END IF;
    IF v_post.status <> 'open' OR v_post.expires_at <= now() OR v_post_hidden THEN
      RAISE EXCEPTION 'post_unavailable'
        USING ERRCODE = 'P0001';
    END IF;
    INSERT INTO public.threads(post_id, kind, created_by)
      VALUES (p_post_id, 'group', v_uid)
    RETURNING
      id
    INTO
      v_thread;
    INSERT INTO public.thread_participants(thread_id, user_id, role)
      VALUES (v_thread, v_uid, 'owner')
    ON CONFLICT (thread_id, user_id)
      DO UPDATE SET
        left_at = NULL,
        left_reason = NULL
      WHERE
        thread_participants.left_at IS NOT NULL;
  ELSE
    SELECT
      COALESCE(array_agg(x), ARRAY[]::uuid[])
    INTO
      v_additions
    FROM
      unnest(v_targets) AS x
WHERE
  NOT EXISTS (
    SELECT
      1
    FROM
      public.thread_participants tp
    WHERE
      tp.thread_id = v_thread
      AND tp.user_id = x
      AND tp.left_at IS NULL);
    IF COALESCE(array_length(v_additions, 1), 0) > 0 AND (v_post.status <> 'open' OR v_post.expires_at <= now() OR v_post_hidden) THEN
      RAISE EXCEPTION 'post_unavailable'
        USING ERRCODE = 'P0001';
    END IF;
  END IF;

  UPDATE
    public.thread_participants tp
  SET
    left_at = now(),
    left_reason = 'removed'
  WHERE
    tp.thread_id = v_thread
    AND tp.role <> 'owner'
    AND tp.left_at IS NULL
    AND NOT (tp.user_id = ANY (v_targets));

INSERT INTO public.thread_participants(thread_id, user_id, role)
SELECT
  v_thread,
  x,
  'member'
FROM
  unnest(v_targets) AS x
ON CONFLICT (thread_id,
  user_id)
  DO UPDATE SET
    left_at = NULL,
    left_reason = NULL,
    joined_at = now(),
    last_read_at = NULL
  WHERE
    thread_participants.left_at IS NOT NULL;

  RETURN v_thread;
END
$function$;

-- guarded function: unblock_user
CREATE OR REPLACE FUNCTION public.unblock_user(p_target_id uuid)
  RETURNS void
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO 'public', 'extensions', 'pg_temp'
  AS $function$
DECLARE
  v_uid uuid := auth.uid();
BEGIN
  PERFORM
    public._assert_account_active();
  IF v_uid IS NULL THEN
    RAISE EXCEPTION 'not_authenticated'
      USING ERRCODE = '28000';
  END IF;
  IF p_target_id IS NULL THEN
    RAISE EXCEPTION 'invalid_target'
      USING ERRCODE = '22023';
  END IF;
  UPDATE
    public.blocks
  SET
    ended_at = now()
  WHERE
    performer_id = v_uid
    AND target_id = p_target_id
    AND ended_at IS NULL;
END
$function$;

-- guarded function: undo_swipe
CREATE OR REPLACE FUNCTION public.undo_swipe(p_post_id uuid)
  RETURNS void
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO 'public', 'extensions', 'pg_temp'
  AS $function$
DECLARE
  v_uid uuid := auth.uid();
BEGIN
  PERFORM
    public._assert_account_active();
  IF v_uid IS NULL THEN
    RAISE EXCEPTION 'not_authenticated'
      USING ERRCODE = '28000';
  END IF;
  DELETE FROM public.swipes
  WHERE user_id = v_uid
    AND post_id = p_post_id;
END
$function$;

-- guarded function: upsert_my_profile
CREATE OR REPLACE FUNCTION public.upsert_my_profile(p_handle text, p_languages text[], p_longitude double precision, p_latitude double precision, p_area_label text)
  RETURNS void
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO 'public', 'extensions', 'pg_temp'
  AS $function$
DECLARE
  v_uid uuid := auth.uid();
  v_loc extensions.geography;
BEGIN
  PERFORM
    public._assert_account_active();
  IF v_uid IS NULL THEN
    RAISE EXCEPTION 'not_authenticated'
      USING ERRCODE = '28000';
  END IF;
  IF p_handle IS NULL OR char_length(btrim(p_handle)) = 0 THEN
    RAISE EXCEPTION 'handle_required'
      USING ERRCODE = '22023';
  END IF;
  IF p_languages IS NULL OR array_length(p_languages, 1) IS NULL THEN
    RAISE EXCEPTION 'languages_required'
      USING ERRCODE = '22023';
  END IF;

  IF p_longitude IS NOT NULL AND p_latitude IS NOT NULL THEN
    v_loc := extensions.st_point(p_longitude, p_latitude)::extensions.geography;
  END IF;

  INSERT INTO public.profiles(id, handle, languages, location, area_label)
    VALUES (v_uid, btrim(p_handle), p_languages, v_loc, p_area_label)
  ON CONFLICT (id)
    DO UPDATE SET
      handle = EXCLUDED.handle,
      languages = EXCLUDED.languages,
      location = CASE WHEN EXCLUDED.location IS NOT NULL THEN
        EXCLUDED.location
      WHEN btrim(COALESCE(p_area_label, '')) IS DISTINCT FROM btrim(COALESCE(public.profiles.area_label, '')) THEN
        NULL
      ELSE
        public.profiles.location
      END,
      area_label = COALESCE(EXCLUDED.area_label, public.profiles.area_label),
      updated_at = now();
END
$function$;

-- direct-access RLS policies include account standing -----------------------------------
DROP POLICY IF EXISTS profiles_select_own ON public.profiles;

CREATE POLICY profiles_select_own ON public.profiles
  FOR SELECT
  USING (auth.uid() = id
    AND public._is_account_active());

DROP POLICY IF EXISTS posts_select_own ON public.posts;

CREATE POLICY posts_select_own ON public.posts
  FOR SELECT
  USING (auth.uid() = author_id
    AND public._is_account_active());

DROP POLICY IF EXISTS swipes_select_own ON public.swipes;

CREATE POLICY swipes_select_own ON public.swipes
  FOR SELECT
  USING (auth.uid() = user_id
    AND public._is_account_active());

DROP POLICY IF EXISTS threads_select_member ON public.threads;

CREATE POLICY threads_select_member ON public.threads
  FOR SELECT
  USING (public._is_account_active()
    AND public._can_read_thread(id));

DROP POLICY IF EXISTS messages_select_member ON public.messages;

CREATE POLICY messages_select_member ON public.messages
  FOR SELECT
  USING (public._is_account_active()
    AND public._can_read_message(thread_id, created_at)
    AND NOT public._is_message_moderation_hidden(messages.id));

DROP POLICY IF EXISTS messages_insert_member ON public.messages;

CREATE POLICY messages_insert_member ON public.messages
  FOR INSERT
  WITH CHECK (public._is_account_active()
  AND sender_id = auth.uid()
  AND public._can_send_message(thread_id));
