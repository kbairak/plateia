-- 0010_reports.sql — report post/message storage and submission RPCs.
--
-- Reports are passive records for future moderation: one open cycle per target,
-- one report per reporter per cycle, references only (no snapshots).
CREATE TABLE IF NOT EXISTS public.report_cycles(
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  post_id uuid REFERENCES public.posts(id) ON DELETE CASCADE,
  message_id uuid REFERENCES public.messages(id) ON DELETE CASCADE,
  opened_at timestamptz NOT NULL DEFAULT now(),
  closed_at timestamptz,
  CONSTRAINT report_cycles_one_target CHECK ((post_id IS NOT NULL) <>(message_id IS NOT NULL))
);

CREATE UNIQUE INDEX IF NOT EXISTS report_cycles_one_open_post ON public.report_cycles(post_id)
WHERE
  closed_at IS NULL AND post_id IS NOT NULL;

CREATE UNIQUE INDEX IF NOT EXISTS report_cycles_one_open_message ON public.report_cycles(message_id)
WHERE
  closed_at IS NULL AND message_id IS NOT NULL;

CREATE INDEX IF NOT EXISTS report_cycles_post_idx ON public.report_cycles(post_id);

CREATE INDEX IF NOT EXISTS report_cycles_message_idx ON public.report_cycles(message_id);

CREATE TABLE IF NOT EXISTS public.reports(
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  cycle_id uuid NOT NULL REFERENCES public.report_cycles(id) ON DELETE CASCADE,
  reporter_id uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  reason_code text NOT NULL CHECK (reason_code IN ('spam', 'harassment', 'hate', 'violence', 'sexual_content', 'other')),
  details text CHECK (details IS NULL OR char_length(details) <= 500),
  created_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE (cycle_id, reporter_id)
);

CREATE INDEX IF NOT EXISTS reports_reporter_idx ON public.reports(reporter_id);

ALTER TABLE public.report_cycles ENABLE ROW LEVEL SECURITY;

ALTER TABLE public.reports ENABLE ROW LEVEL SECURITY;

REVOKE ALL ON TABLE public.report_cycles FROM public, anon, authenticated;

REVOKE ALL ON TABLE public.reports FROM public, anon, authenticated;

CREATE OR REPLACE FUNCTION public.report_post(p_post_id uuid, p_reason_code text, p_details text)
  RETURNS void
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path = public, extensions, pg_temp
  AS $$
DECLARE
  v_uid uuid := auth.uid();
  v_post public.posts;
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
    v_post
  FROM
    public.posts p
  WHERE
    p.id = p_post_id;
  IF NOT FOUND OR v_post.status <> 'open' OR v_post.expires_at <= now() OR v_post.author_id = v_uid OR public._is_blocked_pair(v_uid, v_post.author_id) THEN
    RAISE EXCEPTION 'post_unavailable'
      USING ERRCODE = 'P0001';
  END IF;
  IF p_reason_code = 'sexual_content' AND v_post.nsfw THEN
    RAISE EXCEPTION 'invalid_reason'
      USING ERRCODE = '22023';
  END IF;
  SELECT
    rc.id
  INTO
    v_cycle
  FROM
    public.report_cycles rc
  WHERE
    rc.post_id = p_post_id
    AND rc.closed_at IS NULL
  LIMIT 1;
  IF v_cycle IS NULL THEN
    INSERT INTO public.report_cycles(post_id)
      VALUES (p_post_id)
    ON CONFLICT (post_id)
  WHERE
    closed_at IS NULL
    AND post_id IS NOT NULL
      DO NOTHING;
    SELECT
      rc.id
    INTO
      v_cycle
    FROM
      public.report_cycles rc
    WHERE
      rc.post_id = p_post_id
      AND rc.closed_at IS NULL
    LIMIT 1;
  END IF;
  INSERT INTO public.reports(cycle_id, reporter_id, reason_code, details)
    VALUES (v_cycle, v_uid, p_reason_code, v_details)
  ON CONFLICT (cycle_id, reporter_id)
    DO NOTHING;
END
$$;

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
    m.id = p_message_id;
  IF NOT FOUND OR v_message.sender_id = v_uid OR NOT public._is_message_visible_to(v_uid, v_message.thread_id, v_message.created_at) THEN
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
  LIMIT 1;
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
    LIMIT 1;
  END IF;
  INSERT INTO public.reports(cycle_id, reporter_id, reason_code, details)
    VALUES (v_cycle, v_uid, p_reason_code, v_details)
  ON CONFLICT (cycle_id, reporter_id)
    DO NOTHING;
END
$$;

REVOKE ALL ON FUNCTION public.report_post(uuid, text, text) FROM public, anon;

GRANT EXECUTE ON FUNCTION public.report_post(uuid, text, text) TO authenticated;

REVOKE ALL ON FUNCTION public.report_message(uuid, text, text) FROM public, anon;

GRANT EXECUTE ON FUNCTION public.report_message(uuid, text, text) TO authenticated;
