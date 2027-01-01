-- 0005_group_in_chats.sql — group chats appear in Chats as soon as someone joins.
--
-- Direct threads still stay hidden until the first message; a group thread with
-- at least two members is listed immediately (empty groups use "Say hello").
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
      AND (EXISTS (
          SELECT
            1
          FROM
            public.messages m
          WHERE
            m.thread_id = t.id)
          OR (t.kind = 'group'
            AND (
              SELECT
                count(*)::int
              FROM
                public.thread_participants tp
              WHERE
                tp.thread_id = t.id) > 1))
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

REVOKE ALL ON FUNCTION public.get_my_threads(integer, text, text, uuid, uuid) FROM public, anon;

GRANT EXECUTE ON FUNCTION public.get_my_threads(integer, text, text, uuid, uuid) TO authenticated;
