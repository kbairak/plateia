-- 0012_moderation_inbox.sql — private moderator allowlist and read-only open-report inbox RPC.
CREATE TABLE IF NOT EXISTS public.moderation_allowlist(
  user_id uuid PRIMARY KEY REFERENCES auth.users(id) ON DELETE CASCADE,
  created_at timestamptz NOT NULL DEFAULT now()
);

ALTER TABLE public.moderation_allowlist ENABLE ROW LEVEL SECURITY;

REVOKE ALL ON TABLE public.moderation_allowlist FROM public, anon, authenticated;

CREATE INDEX IF NOT EXISTS report_cycles_open_opened_idx ON public.report_cycles(opened_at, id)
WHERE
  closed_at IS NULL;

CREATE INDEX IF NOT EXISTS reports_cycle_created_idx ON public.reports(cycle_id, created_at, id);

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
      jsonb_build_object('id', p.id, 'text', p.text, 'author_handle', ap.handle, 'lang', p.lang, 'nsfw', p.nsfw, 'area_label', p.area_label, 'status', p.status::text, 'created_at', p.created_at)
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

REVOKE ALL ON FUNCTION public.get_moderation_report_cycles(integer, text) FROM public, anon;

GRANT EXECUTE ON FUNCTION public.get_moderation_report_cycles(integer, text) TO authenticated;
