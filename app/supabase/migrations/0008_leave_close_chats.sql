-- 0008_leave_close_chats.sql — leave/rejoin states and close/reopen gates.
--
-- Adds voluntary-left vs removed departure reasons, group close state on
-- threads, direct per-member close flags on participants, read helpers for
-- frozen left history, and mutation RPCs for leave/rejoin/close/reopen.
ALTER TABLE public.threads
  ADD COLUMN IF NOT EXISTS closed_at timestamptz;

ALTER TABLE public.thread_participants
  ADD COLUMN IF NOT EXISTS left_reason text,
  ADD COLUMN IF NOT EXISTS closed_at timestamptz;

-- Legacy soft-deleted rows came from the soft-delete foundation before
-- voluntary leave existed; classify them as originator removals.
UPDATE
  public.thread_participants
SET
  left_reason = 'removed'
WHERE
  left_at IS NOT NULL
  AND left_reason IS NULL;

ALTER TABLE public.thread_participants
  DROP CONSTRAINT IF EXISTS thread_participants_left_reason_check;

ALTER TABLE public.thread_participants
  ADD CONSTRAINT thread_participants_left_reason_check CHECK (left_reason IS NULL OR left_reason IN ('left', 'removed'));

ALTER TABLE public.thread_participants
  DROP CONSTRAINT IF EXISTS thread_participants_left_state_check;

ALTER TABLE public.thread_participants
  ADD CONSTRAINT thread_participants_left_state_check CHECK ((left_at IS NULL AND left_reason IS NULL) OR (left_at IS NOT NULL AND left_reason IS NOT NULL));

-- read helpers -----------------------------------------------------------------
CREATE OR REPLACE FUNCTION public._can_read_thread(p_thread_id uuid)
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
        AND tp.user_id = auth.uid()
        AND(tp.left_at IS NULL
          OR tp.left_reason = 'left'));
$$;

REVOKE ALL ON FUNCTION public._can_read_thread(uuid) FROM public, anon;

GRANT EXECUTE ON FUNCTION public._can_read_thread(uuid) TO authenticated;

DROP POLICY IF EXISTS threads_select_member ON public.threads;

CREATE POLICY threads_select_member ON public.threads
  FOR SELECT
  USING (public._can_read_thread(id));

CREATE OR REPLACE FUNCTION public._is_message_visible_to(p_user uuid, p_thread_id uuid, p_created_at timestamptz)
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
        AND tp.user_id = p_user
        AND(tp.left_at IS NULL
          OR(tp.left_reason = 'left'
            AND p_created_at <= tp.left_at)))
    AND NOT EXISTS(
      SELECT
        1
      FROM
        public.threads t
        JOIN public.thread_participants owner_tp ON owner_tp.thread_id = t.id
          AND owner_tp.role = 'owner'
          AND owner_tp.left_at IS NULL
        JOIN public.blocks b ON b.ended_at IS NULL
          AND b.performer_id = owner_tp.user_id
          AND b.target_id = p_user
          AND p_created_at > b.started_at
      WHERE
        t.id = p_thread_id
        AND t.kind = 'group');
$$;

REVOKE ALL ON FUNCTION public._is_message_visible_to(uuid, uuid, timestamptz) FROM public, anon, authenticated;

CREATE OR REPLACE FUNCTION public._can_send_message(p_thread_id uuid)
  RETURNS boolean
  LANGUAGE plpgsql
  STABLE
  SECURITY DEFINER
  SET search_path = public, extensions, pg_temp
  AS $$
DECLARE
  v_uid uuid := auth.uid();
  v_kind public.thread_kind;
  v_group_closed boolean;
BEGIN
  IF v_uid IS NULL THEN
    RETURN FALSE;
  END IF;
  SELECT
    t.kind,
    t.closed_at IS NOT NULL
  INTO
    v_kind,
    v_group_closed
  FROM
    public.threads t
    JOIN public.thread_participants me ON me.thread_id = t.id
      AND me.user_id = v_uid
      AND me.left_at IS NULL
  WHERE
    t.id = p_thread_id;
  IF v_kind IS NULL THEN
    RETURN FALSE;
  END IF;
  IF v_kind = 'group' AND v_group_closed THEN
    RETURN FALSE;
  END IF;
  IF v_kind = 'direct' THEN
    IF EXISTS (
      SELECT
        1
      FROM
        public.thread_participants closed_tp
      WHERE
        closed_tp.thread_id = p_thread_id
        AND closed_tp.left_at IS NULL
        AND closed_tp.closed_at IS NOT NULL) THEN
    RETURN FALSE;
  END IF;
  RETURN NOT EXISTS (
    SELECT
      1
    FROM
      public.thread_participants other
      JOIN public.blocks b ON b.ended_at IS NULL
        AND ((b.performer_id = v_uid
            AND b.target_id = other.user_id)
          OR (b.performer_id = other.user_id
            AND b.target_id = v_uid))
    WHERE
      other.thread_id = p_thread_id
      AND other.user_id <> v_uid
      AND other.left_at IS NULL);
END IF;
  RETURN NOT EXISTS (
    SELECT
      1
    FROM
      public.thread_participants owner_tp
      JOIN public.blocks b ON b.ended_at IS NULL
        AND b.performer_id = owner_tp.user_id
        AND b.target_id = v_uid
    WHERE
      owner_tp.thread_id = p_thread_id
      AND owner_tp.role = 'owner'
      AND owner_tp.left_at IS NULL);
END
$$;

REVOKE ALL ON FUNCTION public._can_send_message(uuid) FROM public, anon;

GRANT EXECUTE ON FUNCTION public._can_send_message(uuid) TO authenticated;

-- mutations -------------------------------------------------------------------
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
  v_left_at timestamptz;
  v_left_reason text;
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
    tp.role,
    tp.left_at,
    tp.left_reason
  INTO
    v_role,
    v_left_at,
    v_left_reason
  FROM
    public.thread_participants tp
  WHERE
    tp.thread_id = p_thread_id
    AND tp.user_id = v_uid;
  IF v_role IS NULL THEN
    RAISE EXCEPTION 'forbidden'
      USING ERRCODE = '42501';
  END IF;
  IF v_left_at IS NOT NULL THEN
    IF v_left_reason = 'left' THEN
      RETURN;
    END IF;
    RAISE EXCEPTION 'forbidden'
      USING ERRCODE = '42501';
  END IF;
  IF v_role = 'owner' THEN
    RAISE EXCEPTION 'owner_cannot_leave'
      USING ERRCODE = '22023';
  END IF;
  UPDATE
    public.thread_participants tp
  SET
    left_at = now(),
    left_reason = 'left'
  WHERE
    tp.thread_id = p_thread_id
    AND tp.user_id = v_uid
    AND tp.left_at IS NULL;
END
$$;

CREATE OR REPLACE FUNCTION public.rejoin_group(p_thread_id uuid)
  RETURNS void
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path = public, extensions, pg_temp
  AS $$
DECLARE
  v_uid uuid := auth.uid();
  v_kind public.thread_kind;
  v_left_at timestamptz;
  v_left_reason text;
  v_owner uuid;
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
    tp.left_at,
    tp.left_reason
  INTO
    v_left_at,
    v_left_reason
  FROM
    public.thread_participants tp
  WHERE
    tp.thread_id = p_thread_id
    AND tp.user_id = v_uid;
  IF v_left_at IS NULL AND v_left_reason IS NULL THEN
    IF EXISTS (
      SELECT
        1
      FROM
        public.thread_participants tp
      WHERE
        tp.thread_id = p_thread_id
        AND tp.user_id = v_uid) THEN
    RETURN;
  END IF;
  RAISE EXCEPTION 'forbidden'
    USING ERRCODE = '42501';
END IF;
  IF v_left_reason <> 'left' THEN
    RAISE EXCEPTION 'forbidden'
      USING ERRCODE = '42501';
  END IF;
  SELECT
    tp.user_id
  INTO
    v_owner
  FROM
    public.thread_participants tp
  WHERE
    tp.thread_id = p_thread_id
    AND tp.role = 'owner'
    AND tp.left_at IS NULL
  LIMIT 1;
  IF v_owner IS NOT NULL AND public._is_blocked_pair(v_uid, v_owner) THEN
    RAISE EXCEPTION 'rejoin_blocked'
      USING ERRCODE = 'P0001';
  END IF;
  UPDATE
    public.thread_participants tp
  SET
    left_at = NULL,
    left_reason = NULL,
    joined_at = now()
  WHERE
    tp.thread_id = p_thread_id
    AND tp.user_id = v_uid
    AND tp.left_reason = 'left';
END
$$;

CREATE OR REPLACE FUNCTION public.close_thread(p_thread_id uuid)
  RETURNS void
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path = public, extensions, pg_temp
  AS $$
DECLARE
  v_uid uuid := auth.uid();
  v_kind public.thread_kind;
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
  IF v_kind IS NULL THEN
    RAISE EXCEPTION 'thread_not_found'
      USING ERRCODE = 'P0002';
  END IF;
  IF v_kind = 'direct' THEN
    UPDATE
      public.thread_participants tp
    SET
      closed_at = COALESCE(tp.closed_at, now())
    WHERE
      tp.thread_id = p_thread_id
      AND tp.user_id = v_uid
      AND tp.left_at IS NULL;
    IF NOT FOUND THEN
      RAISE EXCEPTION 'forbidden'
        USING ERRCODE = '42501';
    END IF;
  ELSE
    UPDATE
      public.threads t
    SET
      closed_at = COALESCE(t.closed_at, now())
    WHERE
      t.id = p_thread_id
      AND EXISTS (
        SELECT
          1
        FROM
          public.thread_participants tp
        WHERE
          tp.thread_id = t.id
          AND tp.user_id = v_uid
          AND tp.role = 'owner'
          AND tp.left_at IS NULL);
    IF NOT FOUND THEN
      RAISE EXCEPTION 'forbidden'
        USING ERRCODE = '42501';
    END IF;
  END IF;
END
$$;

CREATE OR REPLACE FUNCTION public.reopen_thread(p_thread_id uuid)
  RETURNS void
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path = public, extensions, pg_temp
  AS $$
DECLARE
  v_uid uuid := auth.uid();
  v_kind public.thread_kind;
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
  IF v_kind IS NULL THEN
    RAISE EXCEPTION 'thread_not_found'
      USING ERRCODE = 'P0002';
  END IF;
  IF v_kind = 'direct' THEN
    UPDATE
      public.thread_participants tp
    SET
      closed_at = NULL
    WHERE
      tp.thread_id = p_thread_id
      AND tp.user_id = v_uid
      AND tp.left_at IS NULL;
    IF NOT FOUND THEN
      RAISE EXCEPTION 'forbidden'
        USING ERRCODE = '42501';
    END IF;
  ELSE
    UPDATE
      public.threads t
    SET
      closed_at = NULL
    WHERE
      t.id = p_thread_id
      AND EXISTS (
        SELECT
          1
        FROM
          public.thread_participants tp
        WHERE
          tp.thread_id = t.id
          AND tp.user_id = v_uid
          AND tp.role = 'owner'
          AND tp.left_at IS NULL);
    IF NOT FOUND THEN
      RAISE EXCEPTION 'forbidden'
        USING ERRCODE = '42501';
    END IF;
  END IF;
END
$$;

CREATE OR REPLACE FUNCTION public.mark_thread_read(p_thread_id uuid)
  RETURNS void
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path = public, extensions, pg_temp
  AS $$
DECLARE
  v_uid uuid := auth.uid();
  v_left_reason text;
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
    AND tp.user_id = v_uid
    AND tp.left_at IS NULL;
  IF FOUND THEN
    RETURN;
  END IF;
  SELECT
    tp.left_reason
  INTO
    v_left_reason
  FROM
    public.thread_participants tp
  WHERE
    tp.thread_id = p_thread_id
    AND tp.user_id = v_uid;
  IF v_left_reason = 'left' THEN
    RETURN;
  END IF;
  RAISE EXCEPTION 'forbidden'
    USING ERRCODE = '42501';
END
$$;

-- privileges ------------------------------------------------------------------
REVOKE ALL ON FUNCTION public.leave_group(uuid) FROM public, anon;

GRANT EXECUTE ON FUNCTION public.leave_group(uuid) TO authenticated;

REVOKE ALL ON FUNCTION public.rejoin_group(uuid) FROM public, anon;

GRANT EXECUTE ON FUNCTION public.rejoin_group(uuid) TO authenticated;

REVOKE ALL ON FUNCTION public.close_thread(uuid) FROM public, anon;

GRANT EXECUTE ON FUNCTION public.close_thread(uuid) TO authenticated;

REVOKE ALL ON FUNCTION public.reopen_thread(uuid) FROM public, anon;

GRANT EXECUTE ON FUNCTION public.reopen_thread(uuid) TO authenticated;

REVOKE ALL ON FUNCTION public.mark_thread_read(uuid) FROM public, anon;

GRANT EXECUTE ON FUNCTION public.mark_thread_read(uuid) TO authenticated;
