-- 0009_leave_close_reads.sql — leave/close aware thread reads and group guards.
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
    incoming_blocker_handle text,
    my_status text,
    chat_closed boolean,
    you_closed boolean,
    other_closed boolean,
    participant_handles jsonb)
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
  v_my_left_at timestamptz;
  v_my_left_reason text;
  v_my_closed_at timestamptz;
  v_my_status text := 'active';
  v_chat_closed boolean := FALSE;
  v_you_closed boolean := FALSE;
  v_other_closed boolean := FALSE;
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
    tp.thread_id = t.id), '{}'::jsonb);
END
$$;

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
    my_status text,
    chat_closed boolean,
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
      AND NOT public._is_blocked_pair(v_uid, p.author_id)) AS post_excerpt,
(
    SELECT
      EXISTS (
        SELECT
          1
        FROM
          public.posts p
        WHERE
          p.id = mv.post_id
          AND public._is_blocked_pair(v_uid, p.author_id))) AS post_unavailable,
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
          m.body
        FROM
          public.messages m
        WHERE
          m.thread_id = mv.id
          AND (mv.frozen_at IS NULL
            OR m.created_at <= mv.frozen_at)
        ORDER BY
          m.created_at DESC
        LIMIT 1) AS last_body,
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
  v_left_reason text;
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
    IF COALESCE(array_length(v_additions, 1), 0) > 0 AND (v_post.status <> 'open' OR v_post.expires_at <= now()) THEN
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
$$;

CREATE OR REPLACE FUNCTION public.ensure_post_group(p_post_id uuid)
  RETURNS uuid
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path = public, extensions, pg_temp
  AS $$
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
        left_at = NULL,
        left_reason = NULL
      WHERE
        thread_participants.left_at IS NOT NULL;
  END IF;
  RETURN v_thread;
END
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
    DO UPDATE SET
      left_at = NULL,
      left_reason = NULL,
      joined_at = now(),
      last_read_at = NULL
    WHERE
      thread_participants.left_at IS NOT NULL;
  RETURN v_id;
END
$$;

-- privileges ------------------------------------------------------------------
REVOKE ALL ON FUNCTION public.get_thread(uuid) FROM public, anon;

GRANT EXECUTE ON FUNCTION public.get_thread(uuid) TO authenticated;

REVOKE ALL ON FUNCTION public.get_my_threads(integer, text, text, uuid, uuid) FROM public, anon;

GRANT EXECUTE ON FUNCTION public.get_my_threads(integer, text, text, uuid, uuid) TO authenticated;

REVOKE ALL ON FUNCTION public.get_post_group_candidates(uuid) FROM public, anon;

GRANT EXECUTE ON FUNCTION public.get_post_group_candidates(uuid) TO authenticated;

REVOKE ALL ON FUNCTION public.sync_post_group_members(uuid, uuid[]) FROM public, anon;

GRANT EXECUTE ON FUNCTION public.sync_post_group_members(uuid, uuid[]) TO authenticated;

REVOKE ALL ON FUNCTION public.add_peer_to_post_group(uuid) FROM public, anon;

GRANT EXECUTE ON FUNCTION public.add_peer_to_post_group(uuid) TO authenticated;

REVOKE ALL ON FUNCTION public.ensure_post_group(uuid) FROM public, anon;

GRANT EXECUTE ON FUNCTION public.ensure_post_group(uuid) TO authenticated;

REVOKE ALL ON FUNCTION public.start_chat(uuid) FROM public, anon;

GRANT EXECUTE ON FUNCTION public.start_chat(uuid) TO authenticated;
