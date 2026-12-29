-- Sync the database TTL presets with the client options:
-- 5m · 30m · 1h · 3h · 6h · 12h · 1d · 3d · 7d · 14d · 30d.
-- 0003 was already applied hosted, so this is a new additive migration.
CREATE OR REPLACE FUNCTION public.create_post(p_text text, p_ttl_seconds integer, p_nsfw boolean, p_lang text, p_is_remote boolean, p_longitude double precision, p_latitude double precision, p_area_label text)
  RETURNS uuid
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path = public, extensions, pg_temp
  AS $$
DECLARE
  v_uid uuid := auth.uid();
  v_allowed integer[] := ARRAY[300, 1800, 3600, 10800, 21600, 43200, 86400, 259200, 604800, 1209600, 2592000];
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

REVOKE EXECUTE ON FUNCTION public.create_post(text, integer, boolean, text, boolean, double precision, double precision, text) FROM public, anon;

GRANT EXECUTE ON FUNCTION public.create_post(text, integer, boolean, text, boolean, double precision, double precision, text) TO authenticated;
