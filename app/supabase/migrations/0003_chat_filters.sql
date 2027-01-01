-- 0003_chat_filters.sql — post/user chat filters and direct group entry.
--
-- Adds optional post_id and user_id filters to get_my_threads, exposes the
-- direct peer's id alongside the existing handle, and lets a post author
-- create/open the post's group chat before anyone has been added to it.
DROP FUNCTION IF EXISTS public.get_my_threads(integer, text, text);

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

  RETURN QUERY WITH mine AS (
    SELECT
      t.id,
      t.post_id,
      t.kind,
      t.created_at,
(
        SELECT
          max(m.created_at)
        FROM
          public.messages m
        WHERE
          m.thread_id = t.id) AS last_msg_at,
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
      AND EXISTS (
        SELECT
          1
        FROM
          public.messages m
        WHERE
          m.thread_id = t.id)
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
      p.id = mine.post_id) AS post_excerpt,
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
  mine.last_msg_at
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
    is_owner boolean)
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
      AND tp.role = 'owner');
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
      DO NOTHING;
  END IF;
  RETURN v_thread;
END
$$;

REVOKE ALL ON FUNCTION public.get_my_threads(integer, text, text, uuid, uuid) FROM public, anon;

GRANT EXECUTE ON FUNCTION public.get_my_threads(integer, text, text, uuid, uuid) TO authenticated;

REVOKE ALL ON FUNCTION public.get_thread(uuid) FROM public, anon;

GRANT EXECUTE ON FUNCTION public.get_thread(uuid) TO authenticated;

REVOKE ALL ON FUNCTION public.ensure_post_group(uuid) FROM public, anon;

GRANT EXECUTE ON FUNCTION public.ensure_post_group(uuid) TO authenticated;
