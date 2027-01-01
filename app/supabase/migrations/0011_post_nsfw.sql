-- 0011_post_nsfw.sql — author can change a post's NSFW marking after publishing.
CREATE OR REPLACE FUNCTION public.set_post_nsfw(p_post_id uuid, p_nsfw boolean)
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
  IF p_nsfw IS NULL THEN
    RAISE EXCEPTION 'invalid_nsfw'
      USING ERRCODE = '22023';
  END IF;
  UPDATE
    public.posts
  SET
    nsfw = p_nsfw
  WHERE
    id = p_post_id
    AND author_id = v_uid;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'not_editable'
      USING ERRCODE = 'P0001';
  END IF;
END
$$;

REVOKE ALL ON FUNCTION public.set_post_nsfw(uuid, boolean) FROM public, anon;

GRANT EXECUTE ON FUNCTION public.set_post_nsfw(uuid, boolean) TO authenticated;
