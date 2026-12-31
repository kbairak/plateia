-- 0008_upsert_profile_clear_pin_on_area_change.sql — changing the area label
-- without choosing a new pin must not leave the old coordinates attached to the
-- new area. Same-label updates keep the existing pin for backwards compatibility.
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
      location = CASE WHEN EXCLUDED.location IS NOT NULL THEN
        EXCLUDED.location
      WHEN btrim(COALESCE(p_area_label, '')) IS DISTINCT FROM btrim(COALESCE(public.profiles.area_label, '')) THEN
        NULL
      ELSE
        public.profiles.location
      END,
      area_label = COALESCE(EXCLUDED.area_label, public.profiles.area_label),
      updated_at = now();
END
$$;
