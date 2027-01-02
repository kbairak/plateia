-- 0015_message_moderation.sql — report-linked message hide/restore with hard normal-read redaction.
ALTER TABLE public.moderation_actions
  ADD COLUMN IF NOT EXISTS message_id uuid;

ALTER TABLE public.moderation_actions
  DROP CONSTRAINT IF EXISTS moderation_actions_action_type_check;

ALTER TABLE public.moderation_actions
  ADD CONSTRAINT moderation_actions_action_type_check CHECK (action_type IN ('resolve_cycle', 'hide_post', 'restore_post', 'hide_message', 'restore_message'));

ALTER TABLE public.moderation_actions
  DROP CONSTRAINT IF EXISTS moderation_actions_shape;

ALTER TABLE public.moderation_actions
  ADD CONSTRAINT moderation_actions_shape CHECK ((action_type = 'resolve_cycle' AND cycle_id IS NOT NULL AND resolution IS NOT NULL) OR (action_type IN ('hide_post', 'restore_post') AND post_id IS NOT NULL AND cycle_id IS NULL AND message_id IS NULL AND resolution IS NULL) OR (action_type IN ('hide_message', 'restore_message') AND message_id IS NOT NULL AND post_id IS NULL AND cycle_id IS NULL AND resolution IS NULL));

CREATE INDEX IF NOT EXISTS moderation_actions_message_idx ON public.moderation_actions(message_id, created_at);

CREATE TABLE IF NOT EXISTS public.message_moderation_state(
  message_id uuid PRIMARY KEY REFERENCES public.messages(id) ON DELETE CASCADE,
  hidden_at timestamptz NOT NULL DEFAULT now(),
  hidden_by uuid REFERENCES auth.users(id) ON DELETE SET NULL
);

ALTER TABLE public.message_moderation_state ENABLE ROW LEVEL SECURITY;

REVOKE ALL ON TABLE public.message_moderation_state FROM public, anon, authenticated;

CREATE OR REPLACE FUNCTION public.moderator_set_message_hidden(p_message_id uuid, p_hidden boolean)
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
$$;

REVOKE ALL ON FUNCTION public.moderator_set_message_hidden(uuid, boolean) FROM public, anon;

GRANT EXECUTE ON FUNCTION public.moderator_set_message_hidden(uuid, boolean) TO authenticated;

CREATE OR REPLACE FUNCTION public._is_message_moderation_hidden(p_message_id uuid)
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
        public.message_moderation_state mms
      WHERE
        mms.message_id = p_message_id);
$$;

REVOKE ALL ON FUNCTION public._is_message_moderation_hidden(uuid) FROM public, anon;

GRANT EXECUTE ON FUNCTION public._is_message_moderation_hidden(uuid) TO authenticated;

DROP POLICY IF EXISTS messages_select_member ON public.messages;

CREATE POLICY messages_select_member ON public.messages
  FOR SELECT
  USING (public._can_read_message(thread_id, created_at)
    AND NOT public._is_message_moderation_hidden(messages.id));

CREATE OR REPLACE FUNCTION public.report_message(p_message_id uuid, p_reason_code text, p_details text)
  RETURNS void
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path = public, extensions, pg_temp
  AS $$
DECLARE
  v_uid uuid := auth.uid();
  v_message public.messages;
  v_details text;
  v_cycle uuid;
BEGIN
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
$$;

CREATE OR REPLACE FUNCTION public.get_thread_messages(p_thread_id uuid)
  RETURNS TABLE(
    id uuid,
    thread_id uuid,
    sender_id uuid,
    body text,
    created_at timestamptz,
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
$$;

REVOKE ALL ON FUNCTION public.get_thread_messages(uuid) FROM public, anon;

GRANT EXECUTE ON FUNCTION public.get_thread_messages(uuid) TO authenticated;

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
    last_message_moderation_hidden boolean,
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

-- privileges ------------------------------------------------------------------
REVOKE ALL ON FUNCTION public.report_message(uuid, text, text) FROM public, anon;

GRANT EXECUTE ON FUNCTION public.report_message(uuid, text, text) TO authenticated;

REVOKE ALL ON FUNCTION public.get_my_threads(integer, text, text, uuid, uuid) FROM public, anon;

GRANT EXECUTE ON FUNCTION public.get_my_threads(integer, text, text, uuid, uuid) TO authenticated;

REVOKE ALL ON FUNCTION public.get_moderation_report_cycles(integer, text) FROM public, anon;

GRANT EXECUTE ON FUNCTION public.get_moderation_report_cycles(integer, text) TO authenticated;
