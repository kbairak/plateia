-- 0007_soft_thread_participants.sql — make thread membership soft-deletable.
--
-- Adds left_at to thread_participants. Soft-deleted rows are inactive for all
-- existing membership, access, send, push, and display behavior while retaining
-- the row for future leave/rejoin history. Existing delete paths now set
-- left_at; re-add paths revive the row.
ALTER TABLE public.thread_participants
  ADD COLUMN IF NOT EXISTS left_at timestamptz;

CREATE INDEX IF NOT EXISTS thread_participants_active_user_idx ON public.thread_participants(user_id)
WHERE
  left_at IS NULL;

CREATE INDEX IF NOT EXISTS thread_participants_active_thread_idx ON public.thread_participants(thread_id)
WHERE
  left_at IS NULL;

CREATE OR REPLACE FUNCTION public._is_thread_member(p_thread_id uuid)
  RETURNS boolean
  LANGUAGE sql
  STABLE
  SECURITY DEFINER
  SET search_path TO 'public', 'extensions', 'pg_temp'
  AS $function$
  SELECT
    EXISTS(
      SELECT
        1
      FROM
        public.thread_participants tp
      WHERE
        tp.thread_id = p_thread_id
        AND tp.user_id = auth.uid()
        AND tp.left_at IS NULL);
$function$;

CREATE OR REPLACE FUNCTION public._is_message_visible_to(p_user uuid, p_thread_id uuid, p_created_at timestamp with time zone)
  RETURNS boolean
  LANGUAGE sql
  STABLE
  SECURITY DEFINER
  SET search_path TO 'public', 'extensions', 'pg_temp'
  AS $function$
  SELECT
    EXISTS(
      SELECT
        1
      FROM
        public.thread_participants tp
      WHERE
        tp.thread_id = p_thread_id
        AND tp.user_id = p_user
        AND tp.left_at IS NULL)
    AND NOT EXISTS(
      SELECT
        1
      FROM
        public.threads t
        JOIN public.thread_participants owner_tp ON owner_tp.thread_id = t.id
          AND owner_tp.role = 'owner'
          AND owner_tp.left_at IS NULL
        JOIN public.blocks b ON b.ended_at IS NULL
          AND b.performer_id = owner_tp.user_id
          AND b.target_id = p_user
          AND p_created_at > b.started_at
      WHERE
        t.id = p_thread_id
        AND t.kind = 'group');
$function$;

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
      AND me.left_at IS NULL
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

CREATE OR REPLACE FUNCTION public._unread_thread_count_for(p_user uuid)
  RETURNS integer
  LANGUAGE sql
  SECURITY DEFINER
  SET search_path TO 'public', 'extensions', 'pg_temp'
  AS $function$
  SELECT
    count(*)::int
  FROM
    public.threads t
    JOIN public.thread_participants tp ON tp.thread_id = t.id
      AND tp.user_id = p_user
      AND tp.left_at IS NULL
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
              AND owner_tp.role = 'owner'
              AND owner_tp.left_at IS NULL)));
$function$;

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

CREATE OR REPLACE FUNCTION public.count_my_interested()
  RETURNS integer
  LANGUAGE sql
  SECURITY DEFINER
  SET search_path TO 'public', 'extensions', 'pg_temp'
  AS $function$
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
            AND tp.user_id = auth.uid()
            AND tp.left_at IS NULL));
$function$;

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
    DO UPDATE SET
      left_at = NULL,
      joined_at = now(),
      last_read_at = NULL
    WHERE
      thread_participants.left_at IS NOT NULL;

  RETURN v_id;
END
$function$;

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
        left_at = NULL
      WHERE
        thread_participants.left_at IS NOT NULL;
  END IF;
INSERT INTO public.thread_participants(thread_id, user_id, role)
  VALUES (v_group, v_peer, 'member')
ON CONFLICT (thread_id, user_id)
  DO UPDATE SET
    left_at = NULL,
    joined_at = now(),
    last_read_at = NULL
  WHERE
    thread_participants.left_at IS NOT NULL;
  RETURN v_group;
END
$function$;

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
        left_at = NULL
      WHERE
        thread_participants.left_at IS NOT NULL;
  END IF;
  RETURN v_thread;
END
$function$;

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
WHERE (v_group IS NOT NULL
    AND EXISTS (
      SELECT
        1
      FROM
        public.thread_participants gp
      WHERE
        gp.thread_id = v_group
        AND gp.user_id = c.user_id
        AND gp.left_at IS NULL))
    OR NOT public._is_blocked_pair(v_uid, c.user_id)
ORDER BY
  pr.handle,
  c.user_id;
END
$function$;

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
        tp.thread_id = t.id
        AND tp.left_at IS NULL),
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
      AND tp.left_at IS NULL), '[]'::jsonb)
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
                  AND gp.left_at IS NULL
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
$function$;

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
          AND owner_tp.left_at IS NULL
        LIMIT 1) AS frozen_at,
(
      SELECT
        count(*)::int
      FROM
        public.thread_participants tp
      WHERE
        tp.thread_id = t.id
        AND tp.left_at IS NULL) AS member_count,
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
  WHERE
    EXISTS (
      SELECT
        1
      FROM
        public.thread_participants tp
      WHERE
        tp.thread_id = t.id
        AND tp.user_id = v_uid
        AND tp.left_at IS NULL)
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
          AND tp.user_id = v_uid
          AND tp.left_at IS NULL) AS last_read_at,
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
      AND tp_filter.user_id = p_user_id
      AND tp_filter.left_at IS NULL))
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
BEGIN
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
    tp.role
  INTO
    v_role
  FROM
    public.thread_participants tp
  WHERE
    tp.thread_id = p_thread_id
    AND tp.user_id = v_uid
    AND tp.left_at IS NULL;
  IF v_role IS NULL THEN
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
    left_at = now()
  WHERE
    tp.thread_id = p_thread_id
    AND tp.user_id = v_uid
    AND tp.left_at IS NULL;
END
$function$;

CREATE OR REPLACE FUNCTION public.mark_thread_read(p_thread_id uuid)
  RETURNS void
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO 'public', 'extensions', 'pg_temp'
  AS $function$
DECLARE
  v_uid uuid := auth.uid();
BEGIN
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
  IF NOT FOUND THEN
    RAISE EXCEPTION 'forbidden'
      USING ERRCODE = '42501';
  END IF;
END
$function$;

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
      DO UPDATE SET
        left_at = NULL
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
    IF COALESCE(array_length(v_additions, 1), 0) > 0 AND (v_post.status <> 'open' OR v_post.expires_at <= now()) THEN
      RAISE EXCEPTION 'post_unavailable'
        USING ERRCODE = 'P0001';
    END IF;
  END IF;

  UPDATE
    public.thread_participants tp
  SET
    left_at = now()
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
    joined_at = now(),
    last_read_at = NULL
  WHERE
    thread_participants.left_at IS NOT NULL;

  RETURN v_thread;
END
$function$;

CREATE OR REPLACE FUNCTION public.tg_cleanup_thread_after_member_delete()
  RETURNS TRIGGER
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO 'public', 'extensions', 'pg_temp'
  AS $function$
DECLARE
  v_kind public.thread_kind;
BEGIN
  SELECT
    t.kind
  INTO
    v_kind
  FROM
    public.threads t
  WHERE
    t.id = OLD.thread_id;
  IF v_kind IS NULL THEN
    RETURN OLD;
  END IF;
  IF v_kind = 'direct' OR OLD.role = 'owner' THEN
    DELETE FROM public.threads
    WHERE id = OLD.thread_id;
  ELSIF NOT EXISTS (
      SELECT
        1
      FROM
        public.thread_participants tp
      WHERE
        tp.thread_id = OLD.thread_id
        AND tp.left_at IS NULL) THEN
    DELETE FROM public.threads
    WHERE id = OLD.thread_id;
  END IF;
  RETURN OLD;
END
$function$;

CREATE OR REPLACE FUNCTION public.tg_notify_message_push()
  RETURNS TRIGGER
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO 'public', 'extensions', 'pg_temp'
  AS $function$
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
    AND tp.left_at IS NULL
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
$function$;
