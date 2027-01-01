-- 0002_group_chats.sql — one optional group chat per post.
--
-- Generalizes threads from a canonical pair to a membership table so direct
-- chats and post-owned group chats share messages, unread state, realtime and
-- push notifications. Existing direct threads are preserved.
DO $$
BEGIN
  CREATE TYPE public.thread_kind AS ENUM(
    'direct',
    'group'
);
EXCEPTION
  WHEN duplicate_object THEN
    NULL;
END
$$;

ALTER TABLE public.threads
  ADD COLUMN kind public.thread_kind NOT NULL DEFAULT 'direct',
  ADD COLUMN created_by uuid REFERENCES auth.users(id) ON DELETE SET NULL,
  ADD COLUMN direct_key text;

CREATE TABLE IF NOT EXISTS public.thread_participants(
  thread_id uuid NOT NULL REFERENCES public.threads(id) ON DELETE CASCADE,
  user_id uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  role text NOT NULL DEFAULT 'member' CHECK (ROLE IN ('owner', 'member')),
  last_read_at timestamptz,
  joined_at timestamptz NOT NULL DEFAULT now(),
  PRIMARY KEY (thread_id, user_id)
);

CREATE INDEX IF NOT EXISTS thread_participants_user_idx ON public.thread_participants(user_id);

-- Backfill existing direct threads and their read marks into the new form.
UPDATE
  public.threads
SET
  created_by = participant_a,
  direct_key = participant_a::text || ':' || participant_b::text;

INSERT INTO public.thread_participants(thread_id, user_id, role, last_read_at, joined_at)
SELECT
  t.id,
  p.user_id,
  'member',
  r.last_read_at,
  t.created_at
FROM
  public.threads t
  CROSS JOIN LATERAL (
    VALUES (t.participant_a),
(t.participant_b)) p(user_id)
  LEFT JOIN public.thread_reads r ON r.thread_id = t.id
      AND r.user_id = p.user_id;

-- Policies reference the old participant columns, so clear them before dropping.
DROP POLICY IF EXISTS threads_select_member ON public.threads;

DROP POLICY IF EXISTS messages_select_member ON public.messages;

DROP POLICY IF EXISTS messages_insert_member ON public.messages;

ALTER TABLE public.threads
  DROP CONSTRAINT IF EXISTS threads_canonical;

ALTER TABLE public.threads
  DROP CONSTRAINT IF EXISTS threads_post_id_participant_a_participant_b_key;

ALTER TABLE public.threads
  DROP COLUMN participant_a;

ALTER TABLE public.threads
  DROP COLUMN participant_b;

DROP TABLE public.thread_reads;

CREATE UNIQUE INDEX threads_one_direct_per_post_pair ON public.threads(post_id, direct_key)
WHERE
  kind = 'direct';

CREATE UNIQUE INDEX threads_one_group_per_post ON public.threads(post_id)
WHERE
  kind = 'group';

CREATE INDEX threads_post_idx ON public.threads(post_id);

-- New membership table is RPC-only; RLS plus membership checks gate access.
ALTER TABLE public.thread_participants ENABLE ROW LEVEL SECURITY;

REVOKE ALL ON TABLE public.thread_participants FROM public, anon, authenticated;

CREATE OR REPLACE FUNCTION public._is_thread_member(p_thread_id uuid)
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
        AND tp.user_id = auth.uid());
$$;

DROP POLICY IF EXISTS threads_select_member ON public.threads;

CREATE POLICY threads_select_member ON public.threads
  FOR SELECT
  USING (public._is_thread_member(id));

DROP POLICY IF EXISTS messages_select_member ON public.messages;

CREATE POLICY messages_select_member ON public.messages
  FOR SELECT
  USING (public._is_thread_member(thread_id));

DROP POLICY IF EXISTS messages_insert_member ON public.messages;

CREATE POLICY messages_insert_member ON public.messages
  FOR INSERT
  WITH CHECK (sender_id = auth.uid()
  AND public._is_thread_member(thread_id));

-- Direct threads disappear when either participant is deleted. Group chats
-- disappear when their owner is deleted or the last member leaves.
CREATE OR REPLACE FUNCTION public.tg_cleanup_thread_after_member_delete()
  RETURNS TRIGGER
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path = public, extensions, pg_temp
  AS $$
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
        tp.thread_id = OLD.thread_id) THEN
    DELETE FROM public.threads
    WHERE id = OLD.thread_id;
  END IF;
  RETURN OLD;
END
$$;

DROP TRIGGER IF EXISTS thread_participants_cleanup ON public.thread_participants;

CREATE TRIGGER thread_participants_cleanup
  AFTER DELETE ON public.thread_participants
  FOR EACH ROW
  EXECUTE FUNCTION public.tg_cleanup_thread_after_member_delete();

-- interested shortlist lookup uses direct membership only ---------------------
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
      AND p.expires_at > now())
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

-- exact shortlist size for the nav badge (cheap, unpaginated) ------------------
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

-- direct chat creation --------------------------------------------------------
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
DROP FUNCTION IF EXISTS public.get_my_threads(integer, text, text);

CREATE OR REPLACE FUNCTION public.get_my_threads(p_limit integer DEFAULT NULL, p_cursor text DEFAULT NULL, p_role text DEFAULT NULL)
  RETURNS TABLE(
    thread_id uuid,
    post_id uuid,
    post_excerpt text,
    other_handle text,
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

-- mark read -------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.mark_thread_read(p_thread_id uuid)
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
  UPDATE
    public.thread_participants tp
  SET
    last_read_at = now()
  WHERE
    tp.thread_id = p_thread_id
    AND tp.user_id = v_uid;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'forbidden'
      USING ERRCODE = '42501';
  END IF;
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
        AND m.created_at > COALESCE(tp.last_read_at, 'epoch'::timestamptz));
$$;

CREATE OR REPLACE FUNCTION public.count_unread_threads()
  RETURNS integer
  LANGUAGE sql
  SECURITY DEFINER
  SET search_path = public, extensions, pg_temp
  AS $$
  SELECT
    public._unread_thread_count_for(auth.uid());
$$;

-- group chat management -------------------------------------------------------
CREATE OR REPLACE FUNCTION public.get_post_group_candidates(p_post_id uuid)
  RETURNS TABLE(
    group_thread_id uuid,
    user_id uuid,
    handle text,
    in_group boolean)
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
          AND gp.user_id = c.user_id)) AS in_group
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
END LOOP;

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

CREATE OR REPLACE FUNCTION public.leave_group(p_thread_id uuid)
  RETURNS void
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path = public, extensions, pg_temp
  AS $$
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
    AND tp.user_id = v_uid;
  IF v_role IS NULL THEN
    RAISE EXCEPTION 'forbidden'
      USING ERRCODE = '42501';
  END IF;
  IF v_role = 'owner' THEN
    RAISE EXCEPTION 'owner_cannot_leave'
      USING ERRCODE = '22023';
  END IF;
  DELETE FROM public.thread_participants tp
  WHERE tp.thread_id = p_thread_id
    AND tp.user_id = v_uid;
END
$$;

-- Fire-and-forget push dispatch on every new chat message. Every other
-- participant gets their own payload and unread count.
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
    AND tp.user_id <> NEW.sender_id LOOP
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
REVOKE ALL ON FUNCTION public._is_thread_member(uuid) FROM public, anon;

GRANT EXECUTE ON FUNCTION public._is_thread_member(uuid) TO authenticated;

REVOKE ALL ON FUNCTION public.tg_cleanup_thread_after_member_delete() FROM public, anon, authenticated;

REVOKE ALL ON FUNCTION public.get_interested(integer, text) FROM public, anon;

GRANT EXECUTE ON FUNCTION public.get_interested(integer, text) TO authenticated;

REVOKE ALL ON FUNCTION public.count_my_interested() FROM public, anon;

GRANT EXECUTE ON FUNCTION public.count_my_interested() TO authenticated;

REVOKE ALL ON FUNCTION public.start_chat(uuid) FROM public, anon;

GRANT EXECUTE ON FUNCTION public.start_chat(uuid) TO authenticated;

REVOKE ALL ON FUNCTION public.get_my_threads(integer, text, text) FROM public, anon;

GRANT EXECUTE ON FUNCTION public.get_my_threads(integer, text, text) TO authenticated;

REVOKE ALL ON FUNCTION public.get_thread(uuid) FROM public, anon;

GRANT EXECUTE ON FUNCTION public.get_thread(uuid) TO authenticated;

REVOKE ALL ON FUNCTION public.mark_thread_read(uuid) FROM public, anon;

GRANT EXECUTE ON FUNCTION public.mark_thread_read(uuid) TO authenticated;

REVOKE ALL ON FUNCTION public._unread_thread_count_for(uuid) FROM public, anon, authenticated;

REVOKE ALL ON FUNCTION public.count_unread_threads() FROM public, anon;

GRANT EXECUTE ON FUNCTION public.count_unread_threads() TO authenticated;

REVOKE ALL ON FUNCTION public.get_post_group_candidates(uuid) FROM public, anon;

GRANT EXECUTE ON FUNCTION public.get_post_group_candidates(uuid) TO authenticated;

REVOKE ALL ON FUNCTION public.sync_post_group_members(uuid, uuid[]) FROM public, anon;

GRANT EXECUTE ON FUNCTION public.sync_post_group_members(uuid, uuid[]) TO authenticated;

REVOKE ALL ON FUNCTION public.leave_group(uuid) FROM public, anon;

GRANT EXECUTE ON FUNCTION public.leave_group(uuid) TO authenticated;

REVOKE ALL ON FUNCTION public.tg_notify_message_push() FROM public, anon, authenticated;
