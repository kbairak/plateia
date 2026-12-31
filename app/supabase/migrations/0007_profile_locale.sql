-- 0007_profile_locale.sql — nullable UI locale on profiles.
--
-- Additive only: existing profiles keep locale NULL and clients fall back to
-- device/browser language. The old 5-argument upsert_my_profile stays intact
-- so older clients and profile edits never overwrite the UI locale.
ALTER TABLE public.profiles
  ADD COLUMN IF NOT EXISTS locale text;

CREATE OR REPLACE FUNCTION public.set_my_locale(p_locale text)
  RETURNS void
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path = public, extensions, pg_temp
  AS $$
DECLARE
  v_uid uuid := auth.uid();
  v_locale text := btrim(p_locale);
BEGIN
  IF v_uid IS NULL THEN
    RAISE EXCEPTION 'not_authenticated'
      USING ERRCODE = '28000';
  END IF;
  IF v_locale = '' THEN
    v_locale := NULL;
  END IF;
  IF v_locale IS NOT NULL AND v_locale !~ '^[a-z]{2,3}(-[A-Za-z0-9]+)*$' THEN
    RAISE EXCEPTION 'invalid_locale'
      USING ERRCODE = '22023';
  END IF;
  UPDATE
    public.profiles
  SET
    locale = v_locale,
    updated_at = now()
  WHERE
    id = v_uid;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'profile_required'
      USING ERRCODE = '22023';
  END IF;
END
$$;

-- Return type changes, so the old function must be dropped before recreating.
DROP FUNCTION IF EXISTS public.get_my_profile();

CREATE FUNCTION public.get_my_profile()
  RETURNS TABLE(
    id uuid,
    handle text,
    area_label text,
    languages text[],
    locale text,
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
    p.locale,
    p.verified,
(p.location IS NOT NULL)
  FROM
    public.profiles p
  WHERE
    p.id = auth.uid();
$$;

REVOKE ALL ON FUNCTION public.set_my_locale(text) FROM public, anon;

GRANT EXECUTE ON FUNCTION public.set_my_locale(text) TO authenticated;

REVOKE ALL ON FUNCTION public.get_my_profile() FROM public, anon;

GRANT EXECUTE ON FUNCTION public.get_my_profile() TO authenticated;
