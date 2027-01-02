-- 0013_moderation_cycle_resolution.sql — report-cycle resolution, moderation audit, and target/cycle locking.
-- Production has no report data; clear the accepted dev/legacy report dataset to establish strict invariants.
DELETE FROM public.report_cycles;

ALTER TABLE public.report_cycles
  ADD COLUMN IF NOT EXISTS resolution text,
  ADD COLUMN IF NOT EXISTS resolved_by uuid REFERENCES auth.users(id) ON DELETE SET NULL;

ALTER TABLE public.report_cycles
  DROP CONSTRAINT IF EXISTS report_cycles_resolution_check;

ALTER TABLE public.report_cycles
  ADD CONSTRAINT report_cycles_resolution_check CHECK (resolution IS NULL OR resolution IN ('dismissed', 'actioned'));

ALTER TABLE public.report_cycles
  DROP CONSTRAINT IF EXISTS report_cycles_resolution_consistent;

ALTER TABLE public.report_cycles
  ADD CONSTRAINT report_cycles_resolution_consistent CHECK ((closed_at IS NULL AND resolution IS NULL AND resolved_by IS NULL) OR (closed_at IS NOT NULL AND resolution IS NOT NULL));

CREATE TABLE IF NOT EXISTS public.moderation_actions(
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  action_type text NOT NULL CHECK (action_type IN ('resolve_cycle', 'hide_post', 'restore_post')),
  actor_id uuid REFERENCES auth.users(id) ON DELETE SET NULL,
  cycle_id uuid,
  post_id uuid,
  resolution text CHECK (resolution IS NULL OR resolution IN ('dismissed', 'actioned')),
  resulting_state jsonb NOT NULL,
  created_at timestamptz NOT NULL DEFAULT now(),
  CONSTRAINT moderation_actions_shape CHECK ((action_type = 'resolve_cycle' AND cycle_id IS NOT NULL AND resolution IS NOT NULL) OR (action_type IN ('hide_post', 'restore_post') AND post_id IS NOT NULL AND cycle_id IS NULL AND resolution IS NULL))
);

CREATE INDEX IF NOT EXISTS moderation_actions_post_idx ON public.moderation_actions(post_id, created_at);

CREATE INDEX IF NOT EXISTS moderation_actions_cycle_idx ON public.moderation_actions(cycle_id, created_at);

ALTER TABLE public.moderation_actions ENABLE ROW LEVEL SECURITY;

REVOKE ALL ON TABLE public.moderation_actions FROM public, anon, authenticated;

-- Private post moderation visibility state. A side table keeps moderator metadata out of posts'
-- authenticated table-wide SELECT privileges.
CREATE TABLE IF NOT EXISTS public.post_moderation_state(
  post_id uuid PRIMARY KEY REFERENCES public.posts(id) ON DELETE CASCADE,
  hidden_at timestamptz NOT NULL DEFAULT now(),
  hidden_by uuid REFERENCES auth.users(id) ON DELETE SET NULL
);

ALTER TABLE public.post_moderation_state ENABLE ROW LEVEL SECURITY;

REVOKE ALL ON TABLE public.post_moderation_state FROM public, anon, authenticated;

CREATE OR REPLACE FUNCTION public.moderator_resolve_report_cycle(p_cycle_id uuid, p_outcome text)
  RETURNS void
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path = public, extensions, pg_temp
  AS $$
DECLARE
  v_uid uuid := auth.uid();
  v_post_id uuid;
  v_message_id uuid;
  v_locked uuid;
  v_cycle public.report_cycles;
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
  IF p_outcome IS NULL OR p_outcome NOT IN ('dismissed', 'actioned') THEN
    RAISE EXCEPTION 'invalid_resolution'
      USING ERRCODE = '22023';
  END IF;
  SELECT
    rc.post_id,
    rc.message_id
  INTO
    v_post_id,
    v_message_id
  FROM
    public.report_cycles rc
  WHERE
    rc.id = p_cycle_id;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'report_cycle_unavailable'
      USING ERRCODE = 'P0001';
  END IF;
  IF v_post_id IS NOT NULL THEN
    SELECT
      p.id
    INTO
      v_locked
    FROM
      public.posts p
    WHERE
      p.id = v_post_id
    FOR UPDATE;
    IF NOT FOUND THEN
      RAISE EXCEPTION 'report_cycle_unavailable'
        USING ERRCODE = 'P0001';
    END IF;
  ELSE
    SELECT
      m.id
    INTO
      v_locked
    FROM
      public.messages m
    WHERE
      m.id = v_message_id
    FOR UPDATE;
    IF NOT FOUND THEN
      RAISE EXCEPTION 'report_cycle_unavailable'
        USING ERRCODE = 'P0001';
    END IF;
  END IF;
  SELECT
    *
  INTO
    v_cycle
  FROM
    public.report_cycles rc
  WHERE
    rc.id = p_cycle_id
  FOR UPDATE;
  IF NOT FOUND OR v_cycle.post_id IS DISTINCT FROM v_post_id OR v_cycle.message_id IS DISTINCT FROM v_message_id THEN
    RAISE EXCEPTION 'report_cycle_unavailable'
      USING ERRCODE = 'P0001';
  END IF;
  IF v_cycle.closed_at IS NOT NULL THEN
    RAISE EXCEPTION 'report_cycle_already_resolved'
      USING ERRCODE = 'P0001';
  END IF;
  UPDATE
    public.report_cycles
  SET
    closed_at = now(),
    resolution = p_outcome,
    resolved_by = v_uid
  WHERE
    id = p_cycle_id
    AND closed_at IS NULL;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'report_cycle_already_resolved'
      USING ERRCODE = 'P0001';
  END IF;
INSERT INTO public.moderation_actions(action_type, actor_id, cycle_id, post_id, resolution, resulting_state)
  VALUES ('resolve_cycle', v_uid, p_cycle_id, v_post_id, p_outcome, jsonb_build_object('status', 'closed', 'resolution', p_outcome));
END
$$;

REVOKE ALL ON FUNCTION public.moderator_resolve_report_cycle(uuid, text) FROM public, anon;

GRANT EXECUTE ON FUNCTION public.moderator_resolve_report_cycle(uuid, text) TO authenticated;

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
    p.id = p_post_id
  FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'post_unavailable'
      USING ERRCODE = 'P0001';
  END IF;
  IF v_post.status <> 'open' OR v_post.expires_at <= now() OR v_post.author_id = v_uid OR public._is_blocked_pair(v_uid, v_post.author_id) OR EXISTS (
    SELECT
      1
    FROM
      public.post_moderation_state pms
    WHERE
      pms.post_id = p_post_id) THEN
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
  LIMIT 1
  FOR UPDATE;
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
  IF v_message.sender_id = v_uid OR NOT public._is_message_visible_to(v_uid, v_message.thread_id, v_message.created_at) THEN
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

REVOKE ALL ON FUNCTION public.report_post(uuid, text, text) FROM public, anon;

GRANT EXECUTE ON FUNCTION public.report_post(uuid, text, text) TO authenticated;

REVOKE ALL ON FUNCTION public.report_message(uuid, text, text) FROM public, anon;

GRANT EXECUTE ON FUNCTION public.report_message(uuid, text, text) TO authenticated;
