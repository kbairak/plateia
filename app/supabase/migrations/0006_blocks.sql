-- 0006_blocks.sql — user blocking.
--
-- Adds soft directed blocks and enforces mutual post hiding, symmetric direct
-- chat lockout, and originator-only group muting in RPCs and RLS.
CREATE TABLE IF NOT EXISTS public.blocks(
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  performer_id uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  target_id uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  started_at timestamptz NOT NULL DEFAULT now(),
  ended_at timestamptz,
  CONSTRAINT blocks_not_self CHECK (performer_id <> target_id),
  CONSTRAINT blocks_end_after_start CHECK (ended_at IS NULL OR ended_at >= started_at)
);

CREATE UNIQUE INDEX IF NOT EXISTS blocks_one_active_per_pair ON public.blocks(performer_id, target_id)
WHERE
  ended_at IS NULL;

CREATE INDEX IF NOT EXISTS blocks_active_performer_idx ON public.blocks(performer_id)
WHERE
  ended_at IS NULL;

CREATE INDEX IF NOT EXISTS blocks_active_target_idx ON public.blocks(target_id)
WHERE
  ended_at IS NULL;

ALTER TABLE public.blocks ENABLE ROW LEVEL SECURITY;

REVOKE ALL ON TABLE public.blocks FROM public, anon, authenticated;

-- server-only helpers ---------------------------------------------------------
CREATE OR REPLACE FUNCTION public._is_blocked_pair(p_a uuid, p_b uuid)
  RETURNS boolean
  LANGUAGE sql
  STABLE
  SECURITY DEFINER
  SET search_path = public, extensions, pg_temp
  AS $$
  SELECT
    EXISTS(
      SELECT
        1
      FROM
        public.blocks b
      WHERE
        b.ended_at IS NULL
        AND((b.performer_id = p_a
            AND b.target_id = p_b)
          OR(b.performer_id = p_b
            AND b.target_id = p_a)));
$$;

REVOKE ALL ON FUNCTION public._is_blocked_pair(uuid, uuid) FROM public, anon, authenticated;

CREATE OR REPLACE FUNCTION public._is_message_visible_to(p_user uuid, p_thread_id uuid, p_created_at timestamptz)
  RETURNS boolean
  LANGUAGE sql
  STABLE
  SECURITY DEFINER
  SET search_path = public, extensions, pg_temp
  AS $$
  SELECT
    EXISTS(
      SELECT
        1
      FROM
        public.thread_participants tp
      WHERE
        tp.thread_id = p_thread_id
        AND tp.user_id = p_user)
    AND NOT EXISTS(
      SELECT
        1
      FROM
        public.threads t
        JOIN public.thread_participants owner_tp ON owner_tp.thread_id = t.id
          AND owner_tp.role = 'owner'
        JOIN public.blocks b ON b.ended_at IS NULL
          AND b.performer_id = owner_tp.user_id
          AND b.target_id = p_user
          AND p_created_at > b.started_at
      WHERE
        t.id = p_thread_id
        AND t.kind = 'group');
$$;

REVOKE ALL ON FUNCTION public._is_message_visible_to(uuid, uuid, timestamptz) FROM public, anon, authenticated;

CREATE OR REPLACE FUNCTION public._can_read_message(p_thread_id uuid, p_created_at timestamptz)
  RETURNS boolean
  LANGUAGE sql
  STABLE
  SECURITY DEFINER
  SET search_path = public, extensions, pg_temp
  AS $$
  SELECT
    public._is_message_visible_to(auth.uid(), p_thread_id, p_created_at);
$$;

REVOKE ALL ON FUNCTION public._can_read_message(uuid, timestamptz) FROM public, anon;

GRANT EXECUTE ON FUNCTION public._can_read_message(uuid, timestamptz) TO authenticated;

CREATE OR REPLACE FUNCTION public._can_send_message(p_thread_id uuid)
  RETURNS boolean
  LANGUAGE plpgsql
  STABLE
  SECURITY DEFINER
  SET search_path = public, extensions, pg_temp
  AS $$
DECLARE
  v_uid uuid := auth.uid();
  v_kind public.thread_kind;
BEGIN
  IF v_uid IS NULL THEN
    RETURN FALSE;
  END IF;
  SELECT
    t.kind
  INTO
    v_kind
  FROM
    public.threads t
    JOIN public.thread_participants me ON me.thread_id = t.id
      AND me.user_id = v_uid
  WHERE
    t.id = p_thread_id;
  IF v_kind IS NULL THEN
    RETURN FALSE;
  END IF;
  IF v_kind = 'direct' THEN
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
        AND other.user_id <> v_uid);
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
      AND owner_tp.role = 'owner');
END
$$;

REVOKE ALL ON FUNCTION public._can_send_message(uuid) FROM public, anon;

GRANT EXECUTE ON FUNCTION public._can_send_message(uuid) TO authenticated;

-- block RPCs ------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.block_user(p_target_id uuid)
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
$$;

CREATE OR REPLACE FUNCTION public.unblock_user(p_target_id uuid)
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
$$;

CREATE OR REPLACE FUNCTION public.get_my_blocks()
  RETURNS TABLE(
    target_id uuid,
    handle text,
    started_at timestamptz)
  LANGUAGE sql
  STABLE
  SECURITY DEFINER
  SET search_path = public,
  extensions,
  pg_temp
  AS $$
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
$$;

REVOKE ALL ON FUNCTION public.block_user(uuid) FROM public, anon;

GRANT EXECUTE ON FUNCTION public.block_user(uuid) TO authenticated;

REVOKE ALL ON FUNCTION public.unblock_user(uuid) FROM public, anon;

GRANT EXECUTE ON FUNCTION public.unblock_user(uuid) TO authenticated;

REVOKE ALL ON FUNCTION public.get_my_blocks() FROM public, anon;

GRANT EXECUTE ON FUNCTION public.get_my_blocks() TO authenticated;

-- message policies ------------------------------------------------------------
DROP POLICY IF EXISTS messages_select_member ON public.messages;

CREATE POLICY messages_select_member ON public.messages
  FOR SELECT
  USING (public._can_read_message(thread_id, created_at));

DROP POLICY IF EXISTS messages_insert_member ON public.messages;

CREATE POLICY messages_insert_member ON public.messages
  FOR INSERT
  WITH CHECK (sender_id = auth.uid()
  AND public._can_send_message(thread_id));

-- discovery enforcement -------------------------------------------------------
CREATE OR REPLACE FUNCTION public.get_deck(p_reach text, p_sort text, p_radius_km integer, p_include_nsfw boolean, p_languages text[] DEFAULT NULL, p_limit integer DEFAULT NULL, p_cursor text DEFAULT NULL)
  RETURNS TABLE(
    post_id uuid,
    post_text text,
    lang text,
    nsfw boolean,
    is_remote boolean,
    area_label text,
    distance_m integer,
    created_at timestamptz,
    expires_at timestamptz,
    interested_count integer,
    row_cursor text)
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path = public,
  extensions,
  pg_temp
  AS $$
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
$$;

CREATE OR REPLACE FUNCTION public.swipe_post(p_post_id uuid, p_direction public.swipe_direction)
  RETURNS void
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path = public, extensions, pg_temp
  AS $$
DECLARE
  v_uid uuid := auth.uid();
  v_post public.posts;
BEGIN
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
    id = p_post_id;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'post_unavailable'
      USING ERRCODE = 'P0001';
  END IF;
  IF v_post.author_id = v_uid THEN
    RAISE EXCEPTION 'own_post'
      USING ERRCODE = 'P0001';
  END IF;
  IF v_post.status <> 'open' OR v_post.expires_at <= now() THEN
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
$$;

CREATE OR REPLACE FUNCTION public.get_interested(p_limit integer DEFAULT NULL, p_cursor text DEFAULT NULL)
  RETURNS TABLE(
    post_id uuid,
    post_text text,
    lang text,
    nsfw boolean,
    is_remote boolean,
    area_label text,
    distance_m integer,
    created_at timestamptz,
    expires_at timestamptz,
    interested_count integer,
    thread_id uuid,
    row_cursor text)
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path = public,
  extensions,
  pg_temp
  AS $$
DECLARE
  v_uid uuid := auth.uid();
  v_loc extensions.geography;
  v_limit integer := GREATEST(1, LEAST(COALESCE(p_limit, 30), 100));
  v_cur_k1 numeric;
  v_cur_id uuid;
  v_parts text[];
BEGIN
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
              AND tp.user_id = v_uid)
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
$$;

CREATE OR REPLACE FUNCTION public.count_my_interested()
  RETURNS integer
  LANGUAGE sql
  SECURITY DEFINER
  SET search_path = public, extensions, pg_temp
  AS $$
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
            AND tp.user_id = auth.uid()));
$$;

CREATE OR REPLACE FUNCTION public.start_chat(p_post_id uuid)
  RETURNS uuid
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path = public, extensions, pg_temp
  AS $$
DECLARE
  v_uid uuid := auth.uid();
  v_post public.posts;
  v_has boolean;
  v_key text;
  v_id uuid;
BEGIN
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
    id = p_post_id;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'post_unavailable'
      USING ERRCODE = 'P0001';
  END IF;
  IF v_post.status <> 'open' OR v_post.expires_at <= now() THEN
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
    DO NOTHING;

  RETURN v_id;
END
$$;

-- chat list -------------------------------------------------------------------
DROP FUNCTION IF EXISTS public.get_my_threads(integer, text, text, uuid, uuid);

CREATE OR REPLACE FUNCTION public.get_my_threads(p_limit integer DEFAULT NULL, p_cursor text DEFAULT NULL, p_role text DEFAULT NULL, p_post_id uuid DEFAULT NULL, p_user_id uuid DEFAULT NULL)
  RETURNS TABLE(
    thread_id uuid,
    post_id uuid,
    post_excerpt text,
    other_handle text,
    other_user_id uuid,
    last_body text,
    last_at timestamptz,
    kind text,
    member_count integer,
    unread boolean,
    my_role text,
    post_unavailable boolean,
    other_blocked boolean,
    row_cursor text)
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path = public,
  extensions,
  pg_temp
  AS $$
DECLARE
  v_uid uuid := auth.uid();
  v_limit integer := GREATEST(1, LEAST(COALESCE(p_limit, 30), 100));
  v_cur_k1 numeric;
  v_cur_id uuid;
  v_parts text[];
BEGIN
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
        LIMIT 1) AS frozen_at,
(
      SELECT
        count(*)::int
      FROM
        public.thread_participants tp
      WHERE
        tp.thread_id = t.id) AS member_count,
(
      SELECT
        tp.user_id
      FROM
        public.thread_participants tp
      WHERE
        tp.thread_id = t.id
        AND tp.user_id <> v_uid
      LIMIT 1) AS other_id
FROM
  public.threads t
  WHERE
    EXISTS (
      SELECT
        1
      FROM
        public.thread_participants tp
      WHERE
        tp.thread_id = t.id
        AND tp.user_id = v_uid)
),
mine AS (
  SELECT
    mb.id,
    mb.post_id,
    mb.kind,
    mb.created_at,
    mb.frozen_at,
    mb.member_count,
    mb.other_id,
    mb.last_msg_at
  FROM (
    SELECT
      mine_base.*,
(
        SELECT
          max(m.created_at)
        FROM
          public.messages m
        WHERE
          m.thread_id = mine_base.id
          AND (mine_base.frozen_at IS NULL
            OR m.created_at <= mine_base.frozen_at)) AS last_msg_at
    FROM
      mine_base) mb
  WHERE
    EXISTS (
      SELECT
        1
      FROM
        public.messages m
      WHERE
        m.thread_id = mb.id
        AND (mb.frozen_at IS NULL
          OR m.created_at <= mb.frozen_at))
      OR (mb.kind = 'group'
        AND mb.member_count > 1)
),
ROWS AS (
  SELECT
    mine.id,
    mine.post_id,
(
      SELECT
      LEFT (p.text,
        80)
    FROM
      public.posts p
    WHERE
      p.id = mine.post_id
      AND NOT public._is_blocked_pair(v_uid, p.author_id)) AS post_excerpt,
(
      SELECT
        EXISTS (
          SELECT
            1
          FROM
            public.posts p
          WHERE
            p.id = mine.post_id
            AND public._is_blocked_pair(v_uid, p.author_id))) AS post_unavailable,
      CASE WHEN mine.kind = 'direct'
        AND EXISTS (
          SELECT
            1
          FROM
            public.messages m
          WHERE
            m.thread_id = mine.id
            AND m.sender_id = mine.other_id) THEN
          (
            SELECT
              pr.handle
            FROM
              public.profiles pr
            WHERE
              pr.id = mine.other_id)
      ELSE
        NULL
      END AS other_handle,
      CASE WHEN mine.kind = 'direct'
        AND EXISTS (
          SELECT
            1
          FROM
            public.messages m
          WHERE
            m.thread_id = mine.id
            AND m.sender_id = mine.other_id) THEN
        mine.other_id
      ELSE
        NULL
      END AS other_user_id,
(
        SELECT
          m.body
        FROM
          public.messages m
        WHERE
          m.thread_id = mine.id
          AND (mine.frozen_at IS NULL
            OR m.created_at <= mine.frozen_at)
        ORDER BY
          m.created_at DESC
        LIMIT 1) AS last_body,
      COALESCE(mine.last_msg_at, mine.created_at) AS last_at,
      mine.kind::text AS kind,
      mine.member_count,
(
        SELECT
          tp.last_read_at
        FROM
          public.thread_participants tp
        WHERE
          tp.thread_id = mine.id
          AND tp.user_id = v_uid) AS last_read_at,
      mine.created_at,
      mine.last_msg_at,
      mine.other_id,
      mine.frozen_at,
      CASE WHEN mine.kind = 'direct'
        AND mine.other_id IS NOT NULL
        AND EXISTS (
          SELECT
            1
          FROM
            public.blocks b
          WHERE
            b.ended_at IS NULL
            AND b.performer_id = v_uid
            AND b.target_id = mine.other_id) THEN
        TRUE
      ELSE
        FALSE
      END AS other_blocked
    FROM
      mine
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
      AND m.created_at > COALESCE(r.last_read_at, 'epoch'::timestamptz)) AS unread,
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
$$;

-- thread detail ---------------------------------------------------------------
DROP FUNCTION IF EXISTS public.get_thread(uuid);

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
    incoming_blocker_handle text)
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path = public,
  extensions,
  pg_temp
  AS $$
DECLARE
  v_uid uuid := auth.uid();
  t public.threads;
  v_other uuid;
  v_owner uuid;
  v_other_handle text;
  v_post_author uuid;
  v_post_unavailable boolean := FALSE;
  v_composer_blocked boolean := FALSE;
  v_outgoing_block_active boolean := FALSE;
  v_incoming_blocker_handle text;
BEGIN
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
  IF NOT public._is_thread_member(p_thread_id) THEN
    RAISE EXCEPTION 'forbidden'
      USING ERRCODE = '42501';
  END IF;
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
  SELECT
    tp.user_id
  INTO
    v_owner
  FROM
    public.thread_participants tp
  WHERE
    tp.thread_id = t.id
    AND tp.role = 'owner'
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
      p.author_id
    INTO
      v_post_author
    FROM
      public.posts p
    WHERE
      p.id = t.post_id;
    v_post_unavailable := v_post_author IS NOT NULL
      AND public._is_blocked_pair(v_uid, v_post_author);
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
        tp.thread_id = t.id), CASE WHEN t.kind = 'group' THEN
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
      tp.thread_id = t.id), '[]'::jsonb)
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
        AND tp.role = 'owner'),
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
            AND p.expires_at > now())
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
              WHERE
                g.kind = 'group'
                AND g.post_id = t.post_id
                AND gp.user_id = v_other)
              AND NOT public._is_blocked_pair(v_uid, v_other) THEN
        TRUE
      ELSE
        FALSE
      END,
      v_post_unavailable,
      v_composer_blocked,
      v_outgoing_block_active,
      v_incoming_blocker_handle;
END
$$;

-- unread model ----------------------------------------------------------------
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
    JOIN public.thread_participants tp ON tp.thread_id = t.id
      AND tp.user_id = p_user
  WHERE
    EXISTS(
      SELECT
        1
      FROM
        public.messages m
      WHERE
        m.thread_id = t.id
        AND m.sender_id <> p_user
        AND m.created_at > COALESCE(tp.last_read_at, 'epoch'::timestamptz)
        AND NOT(t.kind = 'group'
          AND EXISTS(
            SELECT
              1
            FROM
              public.thread_participants owner_tp
              JOIN public.blocks b ON b.ended_at IS NULL
                AND b.performer_id = owner_tp.user_id
                AND b.target_id = p_user
                AND m.created_at > b.started_at
            WHERE
              owner_tp.thread_id = t.id
              AND owner_tp.role = 'owner')));
$$;

-- group chat management -------------------------------------------------------
DROP FUNCTION IF EXISTS public.get_post_group_candidates(uuid);

CREATE OR REPLACE FUNCTION public.get_post_group_candidates(p_post_id uuid)
  RETURNS TABLE(
    group_thread_id uuid,
    user_id uuid,
    handle text,
    in_group boolean,
    blocked_by_me boolean)
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path = public,
  extensions,
  pg_temp
  AS $$
DECLARE
  v_uid uuid := auth.uid();
  v_author uuid;
  v_group uuid;
BEGIN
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
          AND gp.user_id = c.user_id)) AS in_group,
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
      JOIN public.thread_participants other ON other.thread_id = t.id
        AND other.user_id <> v_uid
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
WHERE (v_group IS NOT NULL
    AND EXISTS (
      SELECT
        1
      FROM
        public.thread_participants gp
      WHERE
        gp.thread_id = v_group
        AND gp.user_id = c.user_id))
    OR NOT public._is_blocked_pair(v_uid, c.user_id)
ORDER BY
  pr.handle,
  c.user_id;
END
$$;

CREATE OR REPLACE FUNCTION public.sync_post_group_members(p_post_id uuid, p_user_ids uuid[] DEFAULT NULL)
  RETURNS uuid
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path = public, extensions, pg_temp
  AS $$
DECLARE
  v_uid uuid := auth.uid();
  v_post public.posts;
  v_thread uuid;
  v_targets uuid[];
  v_target uuid;
  v_additions uuid[];
  v_existing uuid[];
BEGIN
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
      tp.thread_id = v_thread;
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
        JOIN public.thread_participants other ON other.thread_id = t.id
          AND other.user_id = v_target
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
  IF NOT (v_target = ANY (v_existing)) AND public._is_blocked_pair(v_uid, v_target) THEN
    RAISE EXCEPTION 'invalid_group_member'
      USING ERRCODE = '22023';
  END IF;
END LOOP;

  IF v_thread IS NULL THEN
    IF COALESCE(array_length(v_targets, 1), 0) = 0 THEN
      RETURN NULL;
    END IF;
    IF v_post.status <> 'open' OR v_post.expires_at <= now() THEN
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
      DO NOTHING;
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
      AND tp.user_id = x);
    IF COALESCE(array_length(v_additions, 1), 0) > 0 AND (v_post.status <> 'open' OR v_post.expires_at <= now()) THEN
      RAISE EXCEPTION 'post_unavailable'
        USING ERRCODE = 'P0001';
    END IF;
  END IF;

  DELETE FROM public.thread_participants tp
  WHERE tp.thread_id = v_thread
    AND tp.role <> 'owner'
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
  DO NOTHING;

  RETURN v_thread;
END
$$;

CREATE OR REPLACE FUNCTION public.add_peer_to_post_group(p_thread_id uuid)
  RETURNS uuid
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path = public, extensions, pg_temp
  AS $$
DECLARE
  v_uid uuid := auth.uid();
  t public.threads;
  v_post public.posts;
  v_peer uuid;
  v_group uuid;
BEGIN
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
  IF v_post.status <> 'open' OR v_post.expires_at <= now() THEN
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
      DO NOTHING;
  END IF;
INSERT INTO public.thread_participants(thread_id, user_id, role)
  VALUES (v_group, v_peer, 'member')
ON CONFLICT (thread_id, user_id)
  DO NOTHING;
  RETURN v_group;
END
$$;

-- push trigger ----------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.tg_notify_message_push()
  RETURNS TRIGGER
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path = public, extensions, pg_temp
  AS $$
DECLARE
  v_recipient uuid;
  v_url text;
  v_secret text;
  v_subs jsonb;
  v_handle text;
  v_payload jsonb;
BEGIN
  BEGIN
    IF NOT EXISTS (
      SELECT
        1
      FROM
        public.threads t
      WHERE
        t.id = NEW.thread_id) THEN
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

  FOR v_recipient IN
  SELECT
    tp.user_id
  FROM
    public.thread_participants tp
  WHERE
    tp.thread_id = NEW.thread_id
    AND tp.user_id <> NEW.sender_id
    AND public._is_message_visible_to(tp.user_id, NEW.thread_id, NEW.created_at)
    LOOP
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

      IF v_subs IS NOT NULL THEN
        v_payload := jsonb_build_object('thread_id', NEW.thread_id, 'sender_handle',
          LEFT (v_handle, 80), 'body',
          LEFT (btrim(NEW.body), 140), 'unread_count', public._unread_thread_count_for(v_recipient), 'subscriptions', v_subs);

        PERFORM
          net.http_post(url := v_url, body := v_payload, headers := jsonb_build_object('Content-Type', 'application/json', 'x-push-secret', v_secret), timeout_milliseconds := 5000);
      END IF;
    END LOOP;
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

-- privileges ------------------------------------------------------------------
REVOKE ALL ON FUNCTION public._unread_thread_count_for(uuid) FROM public, anon, authenticated;

REVOKE ALL ON FUNCTION public.tg_notify_message_push() FROM public, anon, authenticated;

REVOKE ALL ON FUNCTION public.get_deck(text, text, integer, boolean, text[], integer, text) FROM public, anon;

GRANT EXECUTE ON FUNCTION public.get_deck(text, text, integer, boolean, text[], integer, text) TO authenticated;

REVOKE ALL ON FUNCTION public.swipe_post(uuid, public.swipe_direction) FROM public, anon;

GRANT EXECUTE ON FUNCTION public.swipe_post(uuid, public.swipe_direction) TO authenticated;

REVOKE ALL ON FUNCTION public.get_interested(integer, text) FROM public, anon;

GRANT EXECUTE ON FUNCTION public.get_interested(integer, text) TO authenticated;

REVOKE ALL ON FUNCTION public.count_my_interested() FROM public, anon;

GRANT EXECUTE ON FUNCTION public.count_my_interested() TO authenticated;

REVOKE ALL ON FUNCTION public.start_chat(uuid) FROM public, anon;

GRANT EXECUTE ON FUNCTION public.start_chat(uuid) TO authenticated;

REVOKE ALL ON FUNCTION public.get_my_threads(integer, text, text, uuid, uuid) FROM public, anon;

GRANT EXECUTE ON FUNCTION public.get_my_threads(integer, text, text, uuid, uuid) TO authenticated;

REVOKE ALL ON FUNCTION public.get_thread(uuid) FROM public, anon;

GRANT EXECUTE ON FUNCTION public.get_thread(uuid) TO authenticated;

REVOKE ALL ON FUNCTION public.get_post_group_candidates(uuid) FROM public, anon;

GRANT EXECUTE ON FUNCTION public.get_post_group_candidates(uuid) TO authenticated;

REVOKE ALL ON FUNCTION public.sync_post_group_members(uuid, uuid[]) FROM public, anon;

GRANT EXECUTE ON FUNCTION public.sync_post_group_members(uuid, uuid[]) TO authenticated;

REVOKE ALL ON FUNCTION public.add_peer_to_post_group(uuid) FROM public, anon;

GRANT EXECUTE ON FUNCTION public.add_peer_to_post_group(uuid) TO authenticated;
