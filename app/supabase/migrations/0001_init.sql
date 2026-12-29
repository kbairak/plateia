-- 0001_init.sql — Plateia: complete schema.
--
-- Consolidated from the original 0001–0009 migrations into a single file that
-- represents the final state of the database: types, tables, indexes, triggers,
-- row level security, the public RPC surface, realtime publication, and TTL
-- expiry. Safe to run on a fresh database; `supabase db reset` applies it whole.
CREATE SCHEMA IF NOT EXISTS extensions;

CREATE EXTENSION IF NOT EXISTS postgis WITH SCHEMA extensions;

DO $$
BEGIN
  CREATE TYPE public.post_status AS ENUM(
    'open',
    'closed',
    'expired'
);
EXCEPTION
  WHEN duplicate_object THEN
    NULL;
END
$$;

DO $$
BEGIN
  CREATE TYPE public.swipe_direction AS ENUM(
    'interested',
    'skipped'
);
EXCEPTION
  WHEN duplicate_object THEN
    NULL;
END
$$;

-- profiles -------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS public.profiles(
  id uuid PRIMARY KEY REFERENCES auth.users(id) ON DELETE CASCADE,
  handle text NOT NULL CHECK (char_length(btrim(handle)) BETWEEN 1 AND 40),
  location extensions.geography(Point, 4326),
  area_label text,
  languages text[] NOT NULL DEFAULT '{}'::text[] CHECK (COALESCE(array_length(languages, 1), 0) >= 1),
  verified boolean NOT NULL DEFAULT FALSE,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now()
);

-- posts ----------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS public.posts(
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  author_id uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  text text NOT NULL CHECK (char_length(btrim(text)) BETWEEN 1 AND 500),
  lang text NOT NULL CHECK (lang ~ '^[a-z]{2,3}$'),
  nsfw boolean NOT NULL DEFAULT FALSE,
  is_remote boolean NOT NULL DEFAULT FALSE,
  area_label text,
  location extensions.geography(Point, 4326),
  status public.post_status NOT NULL DEFAULT 'open',
  expires_at timestamptz NOT NULL,
  hidden_at timestamptz,
  report_count integer NOT NULL DEFAULT 0,
  interested_count integer NOT NULL DEFAULT 0,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),
  CONSTRAINT posts_ttl_window CHECK (expires_at > created_at AND expires_at <= created_at + INTERVAL '30 days'),
  CONSTRAINT posts_remote_no_location CHECK (NOT is_remote OR (location IS NULL AND area_label IS NULL))
);

CREATE INDEX IF NOT EXISTS posts_location_gix ON public.posts USING gist(location);

CREATE INDEX IF NOT EXISTS posts_status_expires_idx ON public.posts(status, expires_at);

CREATE INDEX IF NOT EXISTS posts_deck_idx ON public.posts(is_remote, nsfw, lang);

CREATE INDEX IF NOT EXISTS posts_author_idx ON public.posts(author_id, created_at DESC);

-- swipes ---------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS public.swipes(
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  post_id uuid NOT NULL REFERENCES public.posts(id) ON DELETE CASCADE,
  direction public.swipe_direction NOT NULL,
  created_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE (user_id, post_id)
);

CREATE INDEX IF NOT EXISTS swipes_post_idx ON public.swipes(post_id);

-- threads --------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS public.threads(
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  post_id uuid REFERENCES public.posts(id) ON DELETE SET NULL,
  participant_a uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  participant_b uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  created_at timestamptz NOT NULL DEFAULT now(),
  CONSTRAINT threads_canonical CHECK (participant_a < participant_b),
  UNIQUE (post_id, participant_a, participant_b)
);

-- messages -------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS public.messages(
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  thread_id uuid NOT NULL REFERENCES public.threads(id) ON DELETE CASCADE,
  sender_id uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  body text NOT NULL CHECK (char_length(btrim(body)) BETWEEN 1 AND 4000),
  created_at timestamptz NOT NULL DEFAULT now()
);

CREATE INDEX IF NOT EXISTS messages_thread_idx ON public.messages(thread_id, created_at);

-- reports --------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS public.reports(
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  reporter_id uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  post_id uuid NOT NULL REFERENCES public.posts(id) ON DELETE CASCADE,
  reason text NOT NULL CHECK (char_length(btrim(reason)) BETWEEN 1 AND 200),
  created_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE (reporter_id, post_id)
);

CREATE INDEX IF NOT EXISTS reports_post_idx ON public.reports(post_id);

-- blocks ---------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS public.blocks(
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  blocker_id uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  blocked_id uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  created_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE (blocker_id, blocked_id),
  CONSTRAINT blocks_no_self CHECK (blocker_id <> blocked_id)
);

-- thread_reads ---------------------------------------------------------------
-- Per-thread read marks, so the chat list can flag unread chats and the nav can
-- badge how many have unread messages. "Unread" is derived, not stored as a
-- flag: a thread is unread for me when it has a message from the *other*
-- participant newer than the last time I opened it. Reached only through the
-- SECURITY DEFINER RPCs below, so RLS has no policies (nothing reads it direct).
CREATE TABLE IF NOT EXISTS public.thread_reads(
  thread_id uuid NOT NULL REFERENCES public.threads(id) ON DELETE CASCADE,
  user_id uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  last_read_at timestamptz NOT NULL DEFAULT now(),
  PRIMARY KEY (thread_id, user_id)
);

-- triggers -------------------------------------------------------------------
-- derived counters and timestamps
CREATE OR REPLACE FUNCTION public.tg_set_updated_at()
  RETURNS TRIGGER
  LANGUAGE plpgsql
  AS $$
BEGIN
  NEW.updated_at = now();
  RETURN NEW;
END
$$;

DROP TRIGGER IF EXISTS posts_set_updated_at ON public.posts;

CREATE TRIGGER posts_set_updated_at
  BEFORE UPDATE ON public.posts
  FOR EACH ROW
  EXECUTE FUNCTION public.tg_set_updated_at();

-- interested_count tracks transitions into/out of 'interested' only
CREATE OR REPLACE FUNCTION public.tg_swipe_count()
  RETURNS TRIGGER
  LANGUAGE plpgsql
  AS $$
BEGIN
  IF TG_OP = 'INSERT' THEN
    IF NEW.direction = 'interested' THEN
      UPDATE
        public.posts
      SET
        interested_count = interested_count + 1
      WHERE
        id = NEW.post_id;
    END IF;
    RETURN NEW;
  ELSIF TG_OP = 'UPDATE' THEN
    IF OLD.direction = 'interested' AND NEW.direction <> 'interested' THEN
      UPDATE
        public.posts
      SET
        interested_count = GREATEST(interested_count - 1, 0)
      WHERE
        id = NEW.post_id;
    ELSIF OLD.direction <> 'interested'
        AND NEW.direction = 'interested' THEN
        UPDATE
          public.posts
        SET
          interested_count = interested_count + 1
        WHERE
          id = NEW.post_id;
    END IF;
    RETURN NEW;
  ELSE
    IF OLD.direction = 'interested' THEN
      UPDATE
        public.posts
      SET
        interested_count = GREATEST(interested_count - 1, 0)
      WHERE
        id = OLD.post_id;
    END IF;
    RETURN OLD;
  END IF;
END
$$;

DROP TRIGGER IF EXISTS swipes_count ON public.swipes;

CREATE TRIGGER swipes_count
  AFTER INSERT OR UPDATE OR DELETE ON public.swipes
  FOR EACH ROW
  EXECUTE FUNCTION public.tg_swipe_count();

-- report_count + auto-hide after 3 distinct reports (never un-hides)
CREATE OR REPLACE FUNCTION public.tg_report_count()
  RETURNS TRIGGER
  LANGUAGE plpgsql
  AS $$
BEGIN
  UPDATE
    public.posts
  SET
    report_count = report_count + 1,
    hidden_at = CASE WHEN report_count + 1 >= 3 THEN
      COALESCE(hidden_at, now())
    ELSE
      hidden_at
    END
  WHERE
    id = NEW.post_id;
  RETURN NEW;
END
$$;

DROP TRIGGER IF EXISTS reports_count ON public.reports;

CREATE TRIGGER reports_count
  AFTER INSERT ON public.reports
  FOR EACH ROW
  EXECUTE FUNCTION public.tg_report_count();

-- row level security ---------------------------------------------------------
-- Public reads go through SECURITY DEFINER functions; direct table reads are
-- owner/member scoped only.
ALTER TABLE public.profiles ENABLE ROW LEVEL SECURITY;

ALTER TABLE public.posts ENABLE ROW LEVEL SECURITY;

ALTER TABLE public.swipes ENABLE ROW LEVEL SECURITY;

ALTER TABLE public.threads ENABLE ROW LEVEL SECURITY;

ALTER TABLE public.messages ENABLE ROW LEVEL SECURITY;

ALTER TABLE public.reports ENABLE ROW LEVEL SECURITY;

ALTER TABLE public.blocks ENABLE ROW LEVEL SECURITY;

ALTER TABLE public.thread_reads ENABLE ROW LEVEL SECURITY;

-- profiles: only your own row is directly readable
DROP POLICY IF EXISTS profiles_select_own ON public.profiles;

CREATE POLICY profiles_select_own ON public.profiles
  FOR SELECT
  USING (auth.uid() = id);

-- posts: only your own rows are directly readable
DROP POLICY IF EXISTS posts_select_own ON public.posts;

CREATE POLICY posts_select_own ON public.posts
  FOR SELECT
  USING (auth.uid() = author_id);

-- swipes: your own
DROP POLICY IF EXISTS swipes_select_own ON public.swipes;

CREATE POLICY swipes_select_own ON public.swipes
  FOR SELECT
  USING (auth.uid() = user_id);

-- threads: participants only
DROP POLICY IF EXISTS threads_select_member ON public.threads;

CREATE POLICY threads_select_member ON public.threads
  FOR SELECT
  USING (auth.uid() = participant_a
    OR auth.uid() = participant_b);

-- messages: participants read
DROP POLICY IF EXISTS messages_select_member ON public.messages;

CREATE POLICY messages_select_member ON public.messages
  FOR SELECT
  USING (EXISTS (
    SELECT
      1
    FROM
      public.threads t
    WHERE
      t.id = messages.thread_id
      AND (auth.uid() = t.participant_a
      OR auth.uid() = t.participant_b)));

-- messages: participants write, as themselves, and never while blocked either way
DROP POLICY IF EXISTS messages_insert_member ON public.messages;

CREATE POLICY messages_insert_member ON public.messages
  FOR INSERT
  WITH CHECK (sender_id = auth.uid()
  AND EXISTS (
    SELECT
      1
    FROM
      public.threads t
    WHERE
      t.id = messages.thread_id
      AND (auth.uid() = t.participant_a
      OR auth.uid() = t.participant_b)
      AND NOT EXISTS (
        SELECT
          1
        FROM
          public.blocks b
        WHERE (b.blocker_id = t.participant_a
        AND b.blocked_id = t.participant_b)
        OR (b.blocker_id = t.participant_b
        AND b.blocked_id = t.participant_a))));

-- reports: your own
DROP POLICY IF EXISTS reports_select_own ON public.reports;

CREATE POLICY reports_select_own ON public.reports
  FOR SELECT
  USING (auth.uid() = reporter_id);

-- blocks: your own
DROP POLICY IF EXISTS blocks_select_own ON public.blocks;

CREATE POLICY blocks_select_own ON public.blocks
  FOR SELECT
  USING (auth.uid() = blocker_id);

-- functions ------------------------------------------------------------------
-- Public read/mutate RPCs (SECURITY DEFINER). All run with a pinned search_path
-- and reject anonymous callers. Privileges are applied at the end of the file.
-- profile -------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.upsert_my_profile(p_handle text, p_languages text[], p_longitude double precision, p_latitude double precision, p_area_label text)
  RETURNS void
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path = public, extensions, pg_temp
  AS $$
DECLARE
  v_uid uuid := auth.uid();
  v_loc extensions.geography;
BEGIN
  IF v_uid IS NULL THEN
    RAISE EXCEPTION 'not_authenticated'
      USING ERRCODE = '28000';
  END IF;
  IF p_handle IS NULL OR char_length(btrim(p_handle)) = 0 THEN
    RAISE EXCEPTION 'handle_required'
      USING ERRCODE = '22023';
  END IF;
  IF p_languages IS NULL OR array_length(p_languages, 1) IS NULL THEN
    RAISE EXCEPTION 'languages_required'
      USING ERRCODE = '22023';
  END IF;

  IF p_longitude IS NOT NULL AND p_latitude IS NOT NULL THEN
    v_loc := extensions.st_point(p_longitude, p_latitude)::extensions.geography;
  END IF;

  INSERT INTO public.profiles(id, handle, languages, location, area_label)
    VALUES (v_uid, btrim(p_handle), p_languages, v_loc, p_area_label)
  ON CONFLICT (id)
    DO UPDATE SET
      handle = EXCLUDED.handle,
      languages = EXCLUDED.languages,
      location = COALESCE(EXCLUDED.location, public.profiles.location),
      area_label = COALESCE(EXCLUDED.area_label, public.profiles.area_label),
      updated_at = now();
END
$$;

-- create post ---------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.create_post(p_text text, p_ttl_seconds integer, p_nsfw boolean, p_lang text, p_is_remote boolean, p_longitude double precision, p_latitude double precision, p_area_label text)
  RETURNS uuid
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path = public, extensions, pg_temp
  AS $$
DECLARE
  v_uid uuid := auth.uid();
  v_allowed integer[] := ARRAY[3600, 86400, 259200, 604800, 1209600, 2592000];
  v_recent integer;
  v_remote boolean := COALESCE(p_is_remote, FALSE);
  v_loc extensions.geography;
  v_id uuid;
BEGIN
  IF v_uid IS NULL THEN
    RAISE EXCEPTION 'not_authenticated'
      USING ERRCODE = '28000';
  END IF;
  IF p_text IS NULL OR char_length(btrim(p_text)) = 0 OR char_length(p_text) > 500 THEN
    RAISE EXCEPTION 'invalid_text'
      USING ERRCODE = '22023';
  END IF;
  IF p_ttl_seconds IS NULL OR NOT (p_ttl_seconds = ANY (v_allowed)) THEN
    RAISE EXCEPTION 'invalid_ttl'
      USING ERRCODE = '22023';
  END IF;
  IF p_lang IS NULL OR p_lang !~ '^[a-z]{2,3}$' THEN
    RAISE EXCEPTION 'invalid_lang'
      USING ERRCODE = '22023';
  END IF;
  IF v_remote AND ((p_longitude IS NOT NULL OR p_latitude IS NOT NULL) OR p_area_label IS NOT NULL) THEN
    RAISE EXCEPTION 'remote_has_location'
      USING ERRCODE = '22023';
  END IF;

  SELECT
    count(*)
  INTO
    v_recent
  FROM
    public.posts
  WHERE
    author_id = v_uid
    AND created_at > now() - INTERVAL '24 hours';
  IF v_recent >= 10 THEN
    RAISE EXCEPTION 'rate_limited'
      USING ERRCODE = '42901';
  END IF;

  IF NOT v_remote AND p_longitude IS NOT NULL AND p_latitude IS NOT NULL THEN
    v_loc := extensions.st_point(p_longitude, p_latitude)::extensions.geography;
  END IF;

  INSERT INTO public.posts(author_id, text, lang, nsfw, is_remote, location, area_label, expires_at)
    VALUES (v_uid, btrim(p_text), p_lang, COALESCE(p_nsfw, FALSE), v_remote, v_loc, CASE WHEN v_remote THEN
        NULL
      ELSE
        p_area_label
      END, now() + make_interval(secs => p_ttl_seconds))
  RETURNING
    id
  INTO
    v_id;

  RETURN v_id;
END
$$;

-- deck ----------------------------------------------------------------------
-- Keyset pagination. Each call takes an optional p_limit and an opaque p_cursor
-- (the previous page's last row_cursor) and returns a row_cursor per row.
-- Ordering is deterministic with id as the final tiebreak, and the cursor
-- encodes the exact sort key, so pages never skip or duplicate rows even when
-- the set shrinks (the viewer swipes) or grows (new posts) between requests.
--
-- Sort keys are expressed as a fully ascending tuple so a single row comparison
-- can page it:
--   recent/none : (-epoch(created_at), id)
--   nearest     : (coalesce(distance, 1e12), -epoch(created_at), id)
-- The 1e12 sentinel keeps null-distance posts (area-only / remote) last.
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
      AND p.hidden_at IS NULL
      AND p.author_id <> v_uid
      AND NOT EXISTS (
        SELECT
          1
        FROM
          public.swipes s
        WHERE
          s.post_id = p.id
          AND s.user_id = v_uid)
        AND NOT EXISTS (
          SELECT
            1
          FROM
            public.blocks b
          WHERE (b.blocker_id = v_uid
            AND b.blocked_id = p.author_id)
          OR (b.blocker_id = p.author_id
            AND b.blocked_id = v_uid))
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

-- swipe ---------------------------------------------------------------------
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
    id = p_post_id;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'post_unavailable'
      USING ERRCODE = 'P0001';
  END IF;
  IF v_post.author_id = v_uid THEN
    RAISE EXCEPTION 'own_post'
      USING ERRCODE = 'P0001';
  END IF;
  IF v_post.status <> 'open' OR v_post.expires_at <= now() OR v_post.hidden_at IS NOT NULL THEN
    RAISE EXCEPTION 'post_unavailable'
      USING ERRCODE = 'P0001';
  END IF;

  INSERT INTO public.swipes(user_id, post_id, direction)
    VALUES (v_uid, p_post_id, p_direction)
  ON CONFLICT (user_id, post_id)
    DO NOTHING;
END
$$;

-- undo swipe ------------------------------------------------------------------
-- Let a user take back their own swipe so the post returns to the deck. Only the
-- caller's row is touched; the interested_count trigger handles the (un)interest
-- transition if an interested row is removed.
CREATE OR REPLACE FUNCTION public.undo_swipe(p_post_id uuid)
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
  DELETE FROM public.swipes
  WHERE user_id = v_uid
    AND post_id = p_post_id;
END
$$;

-- interested shortlist -------------------------------------------------------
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
        -- Any thread between me and this post's author: the shortlist button
        -- reads "Go to chat" instead of "Start chat" when one already exists.
        SELECT
          t.id
        FROM
          public.threads t
        WHERE
          t.post_id = p.id
          AND (t.participant_a = v_uid
            OR t.participant_b = v_uid)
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
      AND p.hidden_at IS NULL
)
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
-- Counts shortlisted posts that haven't been acted on yet: once a thread exists
-- for the post, it stays in the shortlist as "Go to chat" but no longer counts.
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
    AND p.hidden_at IS NULL
    AND NOT EXISTS(
      SELECT
        1
      FROM
        public.threads t
      WHERE
        t.post_id = p.id
        AND(t.participant_a = auth.uid()
          OR t.participant_b = auth.uid()));
$$;

CREATE OR REPLACE FUNCTION public.discard_interested(p_post_id uuid)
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
    public.swipes
  SET
    direction = 'skipped'
  WHERE
    user_id = auth.uid()
    AND post_id = p_post_id
    AND direction = 'interested';
END
$$;

-- chat ----------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.start_chat(p_post_id uuid)
  RETURNS uuid
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path = public, extensions, pg_temp
  AS $$
DECLARE
  v_uid uuid := auth.uid();
  v_post public.posts;
  v_a uuid;
  v_b uuid;
  v_has boolean;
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
  IF v_post.status <> 'open' OR v_post.expires_at <= now() OR v_post.hidden_at IS NOT NULL THEN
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

  v_a := LEAST(v_uid, v_post.author_id);
  v_b := GREATEST(v_uid, v_post.author_id);

  INSERT INTO public.threads(post_id, participant_a, participant_b)
    VALUES (p_post_id, v_a, v_b)
  ON CONFLICT (post_id, participant_a, participant_b)
    DO UPDATE SET
      post_id = EXCLUDED.post_id
    RETURNING
      id
    INTO
      v_id;

  RETURN v_id;
END
$$;

-- Chat list. `my_role` is 'author' when the thread's post belongs to the caller
-- and 'responder' when the caller started the chat from someone else's post.
-- Posts are `on delete set null`; a thread whose post is gone reads 'responder'.
-- A thread is invisible until someone actually messages: tapping "Start chat"
-- opens a thread row, but it must not signal the other person; the first message
-- is what starts the conversation, both ways. `unread` is true when the other
-- participant has a message newer than the caller's last read mark.
CREATE OR REPLACE FUNCTION public.get_my_threads(p_limit integer DEFAULT NULL, p_cursor text DEFAULT NULL, p_role text DEFAULT NULL)
  RETURNS TABLE(
    thread_id uuid,
    post_id uuid,
    post_excerpt text,
    other_handle text,
    last_body text,
    last_at timestamptz,
    blocked boolean,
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
      CASE WHEN t.participant_a = v_uid THEN
        t.participant_b
      ELSE
        t.participant_a
      END AS other_id,
      t.created_at,
(
        SELECT
          max(m.created_at)
        FROM
          public.messages m
        WHERE
          m.thread_id = t.id) AS last_msg_at
    FROM
      public.threads t
    WHERE (v_uid = t.participant_a
      OR v_uid = t.participant_b)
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
    CASE WHEN EXISTS (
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
    EXISTS (
      SELECT
        1
      FROM
        public.blocks b
      WHERE (b.blocker_id = v_uid
        AND b.blocked_id = mine.other_id)
      OR (b.blocker_id = mine.other_id
        AND b.blocked_id = v_uid)) AS blocked,
  EXISTS (
    SELECT
      1
    FROM
      public.messages m
    WHERE
      m.thread_id = mine.id
      AND m.sender_id <> v_uid
      AND m.created_at > COALESCE((
        SELECT
          r.last_read_at
        FROM public.thread_reads r
      WHERE
        r.thread_id = mine.id
        AND r.user_id = v_uid), 'epoch'::timestamptz)) AS unread,
    CASE WHEN EXISTS (
      SELECT
        1
      FROM
        public.posts p
      WHERE
        p.id = mine.post_id
        AND p.author_id = v_uid) THEN
      'author'
    ELSE
      'responder'
    END AS my_role,
    - EXTRACT(EPOCH FROM COALESCE(mine.last_msg_at, mine.created_at)) AS neg_epoch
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
  r.blocked,
  r.unread,
  r.my_role,
  format('%s|%s', r.neg_epoch, r.id)
FROM
  ROWS r
WHERE (p_role IS NULL
  OR r.my_role = p_role)
AND (p_cursor IS NULL
  OR p_cursor = ''
  OR (r.neg_epoch,
    r.id) >(v_cur_k1,
    v_cur_id))
ORDER BY
  r.neg_epoch ASC,
  r.id ASC
LIMIT v_limit;
END
$$;

CREATE OR REPLACE FUNCTION public.get_thread(p_thread_id uuid)
  RETURNS TABLE(
    thread_id uuid,
    post_id uuid,
    post_excerpt text,
    other_handle text,
    blocked boolean)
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
  IF v_uid <> t.participant_a AND v_uid <> t.participant_b THEN
    RAISE EXCEPTION 'forbidden'
      USING ERRCODE = '42501';
  END IF;
  v_other := CASE WHEN t.participant_a = v_uid THEN
    t.participant_b
  ELSE
    t.participant_a
  END;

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
      p.id = t.post_id), CASE WHEN EXISTS (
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
  EXISTS (
    SELECT
      1
    FROM
      public.blocks b
    WHERE (b.blocker_id = v_uid
      AND b.blocked_id = v_other)
    OR (b.blocker_id = v_other
      AND b.blocked_id = v_uid));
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
  IF NOT EXISTS (
    SELECT
      1
    FROM
      public.threads t
    WHERE
      t.id = p_thread_id
      AND (v_uid = t.participant_a
        OR v_uid = t.participant_b)) THEN
  RAISE EXCEPTION 'forbidden'
    USING ERRCODE = '42501';
END IF;

  INSERT INTO public.thread_reads(thread_id, user_id, last_read_at)
    VALUES (p_thread_id, v_uid, now())
  ON CONFLICT (thread_id, user_id)
    DO UPDATE SET
      last_read_at = now();
END
$$;

-- how many of my threads have unread messages (nav badge) ----------------------
CREATE OR REPLACE FUNCTION public.count_unread_threads()
  RETURNS integer
  LANGUAGE sql
  SECURITY DEFINER
  SET search_path = public, extensions, pg_temp
  AS $$
  SELECT
    count(*)::int
  FROM
    public.threads t
  WHERE(t.participant_a = auth.uid()
    OR t.participant_b = auth.uid())
  AND EXISTS(
    SELECT
      1
    FROM
      public.messages m
    WHERE
      m.thread_id = t.id
      AND m.sender_id <> auth.uid()
      AND m.created_at > COALESCE((
        SELECT
          r.last_read_at
        FROM public.thread_reads r
        WHERE
          r.thread_id = t.id
          AND r.user_id = auth.uid()), 'epoch'::timestamptz));
$$;

-- author actions -------------------------------------------------------------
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
    AND status = 'open';
  IF NOT FOUND THEN
    RAISE EXCEPTION 'not_closable'
      USING ERRCODE = 'P0001';
  END IF;
END
$$;

-- safety ---------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.report_post(p_post_id uuid, p_reason text)
  RETURNS void
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path = public, extensions, pg_temp
  AS $$
DECLARE
  v_uid uuid := auth.uid();
  v_recent integer;
BEGIN
  IF v_uid IS NULL THEN
    RAISE EXCEPTION 'not_authenticated'
      USING ERRCODE = '28000';
  END IF;
  IF p_reason IS NULL OR char_length(btrim(p_reason)) = 0 THEN
    RAISE EXCEPTION 'reason_required'
      USING ERRCODE = '22023';
  END IF;
  SELECT
    count(*)
  INTO
    v_recent
  FROM
    public.reports
  WHERE
    reporter_id = v_uid
    AND created_at > now() - INTERVAL '24 hours';
  IF v_recent >= 20 THEN
    RAISE EXCEPTION 'rate_limited'
      USING ERRCODE = '42901';
  END IF;

  INSERT INTO public.reports(reporter_id, post_id, reason)
    VALUES (v_uid, p_post_id, btrim(p_reason))
  ON CONFLICT (reporter_id, post_id)
    DO NOTHING;
END
$$;

CREATE OR REPLACE FUNCTION public.block_user(p_blocked_id uuid)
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
  IF p_blocked_id = auth.uid() THEN
    RAISE EXCEPTION 'cannot_block_self'
      USING ERRCODE = '22023';
  END IF;
  INSERT INTO public.blocks(blocker_id, blocked_id)
    VALUES(auth.uid(), p_blocked_id)
  ON CONFLICT(blocker_id, blocked_id)
    DO NOTHING;
END
$$;

-- block by post (avoids exposing author IDs to the client) --------------------
CREATE OR REPLACE FUNCTION public.block_author(p_post_id uuid)
  RETURNS void
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path = public, extensions, pg_temp
  AS $$
DECLARE
  v_author uuid;
BEGIN
  IF auth.uid() IS NULL THEN
    RAISE EXCEPTION 'not_authenticated'
      USING ERRCODE = '28000';
  END IF;
  SELECT
    author_id
  INTO
    v_author
  FROM
    public.posts
  WHERE
    id = p_post_id;
  IF v_author IS NULL THEN
    RAISE EXCEPTION 'post_not_found'
      USING ERRCODE = 'P0002';
  END IF;
  IF v_author = auth.uid() THEN
    RAISE EXCEPTION 'cannot_block_self'
      USING ERRCODE = '22023';
  END IF;
  INSERT INTO public.blocks(blocker_id, blocked_id)
    VALUES (auth.uid(), v_author)
  ON CONFLICT (blocker_id, blocked_id)
    DO NOTHING;
END
$$;

-- expiry ---------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.expire_posts()
  RETURNS integer
  LANGUAGE sql
  SECURITY DEFINER
  SET search_path = public, extensions, pg_temp
  AS $$
  WITH upd AS(
    UPDATE
      public.posts
    SET
      status = 'expired',
      updated_at = now()
    WHERE
      status = 'open'
      AND expires_at <= now()
    RETURNING
      1
)
  SELECT
    COALESCE(count(*), 0)::int
  FROM
    upd;
$$;

-- own profile (safe columns + a location presence flag) ---------------------
CREATE OR REPLACE FUNCTION public.get_my_profile()
  RETURNS TABLE(
    id uuid,
    handle text,
    area_label text,
    languages text[],
    verified boolean,
    has_location boolean)
  LANGUAGE sql
  SECURITY DEFINER
  SET search_path = public,
  extensions,
  pg_temp
  AS $$
  SELECT
    p.id,
    p.handle,
    p.area_label,
    p.languages,
    p.verified,
(p.location IS NOT NULL)
  FROM
    public.profiles p
  WHERE
    p.id = auth.uid();
$$;

-- function privileges: authenticated only ------------------------------------
REVOKE EXECUTE ON ALL FUNCTIONS IN SCHEMA public FROM public;

REVOKE EXECUTE ON ALL FUNCTIONS IN SCHEMA public FROM anon;

GRANT EXECUTE ON ALL FUNCTIONS IN SCHEMA public TO authenticated;

-- realtime publication + TTL expiry scheduling --------------------------------
DO $$
BEGIN
  ALTER PUBLICATION supabase_realtime
    ADD TABLE public.messages;
EXCEPTION
  WHEN duplicate_object THEN
    NULL;
  WHEN undefined_object THEN
    NULL;
END
$$;

DO $$
BEGIN
  ALTER PUBLICATION supabase_realtime
    ADD TABLE public.threads;
EXCEPTION
  WHEN duplicate_object THEN
    NULL;
  WHEN undefined_object THEN
    NULL;
END
$$;

-- Expiry is a cleanup job only; read RPCs also filter on expires_at > now().
DO $$
BEGIN
  CREATE EXTENSION IF NOT EXISTS pg_cron;
EXCEPTION
  WHEN OTHERS THEN
    RAISE NOTICE 'pg_cron unavailable: %', SQLERRM;
END
$$;

DO $$
BEGIN
  PERFORM
    cron.schedule('plateia_expire_posts', '* * * * *', 'select public.expire_posts();');
EXCEPTION
  WHEN OTHERS THEN
    RAISE NOTICE 'cron scheduling skipped: %', SQLERRM;
END
$$;
