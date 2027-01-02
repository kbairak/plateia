-- 0014_post_moderation.sql — post hide/restore moderation, normal-surface guards, and derived owner state.
CREATE OR REPLACE FUNCTION public.moderator_set_post_hidden(p_post_id uuid, p_hidden boolean)
  RETURNS void
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path = public, extensions, pg_temp
  AS $$
DECLARE
  v_uid uuid := auth.uid();
  v_locked uuid;
  v_is_hidden boolean;
BEGIN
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
$$;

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
$$;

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
$$;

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
    participant_handles jsonb,
    post_moderation_hidden boolean)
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
  v_post_hidden boolean;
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
  v_post_hidden boolean;
BEGIN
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
$$;

CREATE OR REPLACE FUNCTION public.close_post(p_post_id uuid)
  RETURNS void
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path = public, extensions, pg_temp
  AS $$
BEGIN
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
$$;

CREATE OR REPLACE FUNCTION public.set_post_nsfw(p_post_id uuid, p_nsfw boolean)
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
$$;

CREATE OR REPLACE FUNCTION public.get_moderation_report_cycles(p_limit integer DEFAULT 20, p_cursor text DEFAULT NULL)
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
  v_parts text[];
  v_cur_epoch numeric;
  v_cur_id uuid;
BEGIN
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
    *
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
    END, 'target_id', COALESCE(pc.post_id, pc.message_id), 'opened_at', pc.opened_at, 'report_count', pc.report_count, 'reports',(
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
      jsonb_build_object('thread_id', tm.thread_id, 'post_excerpt',(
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
          COALESCE(jsonb_agg(jsonb_build_object('id', mx.id, 'body', mx.body, 'sender_handle', mx.sender_handle, 'created_at', mx.created_at, 'is_reported', mx.id = tm.id)
            ORDER BY mx.created_at ASC, mx.id ASC), '[]'::jsonb)
      FROM (
        SELECT
          e2.id, e2.body, e2.created_at, sp.handle AS sender_handle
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

CREATE OR REPLACE FUNCTION public.get_my_posts()
  RETURNS TABLE(
    id uuid,
    text text,
    lang text,
    nsfw boolean,
    is_remote boolean,
    area_label text,
    status public.post_status,
    expires_at timestamptz,
    created_at timestamptz,
    interested_count integer,
    moderation_hidden boolean)
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path = public,
  extensions,
  pg_temp
  AS $$
DECLARE
  v_uid uuid := auth.uid();
BEGIN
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
$$;

-- privileges ------------------------------------------------------------------
REVOKE ALL ON FUNCTION public.moderator_set_post_hidden(uuid, boolean) FROM public, anon;

GRANT EXECUTE ON FUNCTION public.moderator_set_post_hidden(uuid, boolean) TO authenticated;

REVOKE ALL ON FUNCTION public.get_moderation_report_cycles(integer, text) FROM public, anon;

GRANT EXECUTE ON FUNCTION public.get_moderation_report_cycles(integer, text) TO authenticated;

REVOKE ALL ON FUNCTION public.get_my_posts() FROM public, anon;

GRANT EXECUTE ON FUNCTION public.get_my_posts() TO authenticated;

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

REVOKE ALL ON FUNCTION public.sync_post_group_members(uuid, uuid[]) FROM public, anon;

GRANT EXECUTE ON FUNCTION public.sync_post_group_members(uuid, uuid[]) TO authenticated;

REVOKE ALL ON FUNCTION public.add_peer_to_post_group(uuid) FROM public, anon;

GRANT EXECUTE ON FUNCTION public.add_peer_to_post_group(uuid) TO authenticated;

REVOKE ALL ON FUNCTION public.ensure_post_group(uuid) FROM public, anon;

GRANT EXECUTE ON FUNCTION public.ensure_post_group(uuid) TO authenticated;

REVOKE ALL ON FUNCTION public.close_post(uuid) FROM public, anon;

GRANT EXECUTE ON FUNCTION public.close_post(uuid) TO authenticated;

REVOKE ALL ON FUNCTION public.set_post_nsfw(uuid, boolean) FROM public, anon;

GRANT EXECUTE ON FUNCTION public.set_post_nsfw(uuid, boolean) TO authenticated;
