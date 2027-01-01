-- 0004_add_to_group.sql — add a direct-chat peer to the post group chat.
--
-- get_thread now tells the post author whether the direct peer can be added
-- with one tap; add_peer_to_post_group creates/reuses the post group, adds the
-- eligible peer, and returns the group thread id.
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
    can_add_to_group boolean)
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
  END IF;

  RETURN QUERY
  SELECT
    t.id,
    t.post_id,
(
      SELECT
      LEFT (p.text,
        80)
    FROM
      public.posts p
    WHERE
      p.id = t.post_id), CASE WHEN t.kind = 'direct'
    AND EXISTS (
      SELECT
        1
      FROM
        public.messages m
      WHERE
        m.thread_id = t.id
        AND m.sender_id = v_other) THEN
    (
      SELECT
        pr.handle
      FROM
        public.profiles pr
      WHERE
        pr.id = v_other)
  ELSE
    NULL
  END,
  CASE WHEN t.kind = 'direct'
    AND EXISTS (
      SELECT
        1
      FROM
        public.messages m
      WHERE
        m.thread_id = t.id
        AND m.sender_id = v_other) THEN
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
        jsonb_agg(jsonb_build_object('user_id', tp.user_id, 'handle', COALESCE(pr.handle, 'someone'), 'role', tp.role)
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
              AND gp.user_id = v_other) THEN
      TRUE
    ELSE
      FALSE
    END;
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

REVOKE ALL ON FUNCTION public.get_thread(uuid) FROM public, anon;

GRANT EXECUTE ON FUNCTION public.get_thread(uuid) TO authenticated;

REVOKE ALL ON FUNCTION public.add_peer_to_post_group(uuid) FROM public, anon;

GRANT EXECUTE ON FUNCTION public.add_peer_to_post_group(uuid) TO authenticated;
