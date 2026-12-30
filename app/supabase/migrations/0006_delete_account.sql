-- 0006_delete_account.sql — signed-in users can permanently delete their own account.
CREATE OR REPLACE FUNCTION public.delete_my_account()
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
  DELETE FROM auth.users
  WHERE id = v_uid;
END
$$;

REVOKE ALL ON FUNCTION public.delete_my_account() FROM public, anon;

GRANT EXECUTE ON FUNCTION public.delete_my_account() TO authenticated;
