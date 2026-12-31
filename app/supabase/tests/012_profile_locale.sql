BEGIN;
CREATE EXTENSION IF NOT EXISTS pgtap WITH SCHEMA extensions;
SET local search_path = extensions, public;
SELECT
  plan(9);
-- privileges
SELECT
  ok(has_function_privilege('authenticated', 'public.get_my_profile()', 'EXECUTE'),
    'authenticated can execute get_my_profile');
SELECT
  ok(has_function_privilege('authenticated', 'public.set_my_locale(text)', 'EXECUTE'),
    'authenticated can execute set_my_locale');
SELECT
  is(has_function_privilege('anon', 'public.set_my_locale(text)', 'EXECUTE'),
    FALSE,
    'anon cannot execute set_my_locale');
SELECT
  is(has_function_privilege('anon', 'public.get_my_profile()', 'EXECUTE'),
    FALSE,
    'anon cannot execute get_my_profile');
-- act as the seeded viewer
SELECT
  set_config('request.jwt.claims', '{"sub":"22222222-2222-2222-2222-222222222222"}', TRUE);
SELECT
  is((
      SELECT
        locale
      FROM
        public.get_my_profile()),
      NULL::text,
      'profile locale starts null');
SELECT
  public.set_my_locale('el');
SELECT
  is((
      SELECT
        locale
      FROM
        public.get_my_profile()),
      'el',
      'set_my_locale persists locale');
-- legacy 5-arg upsert must not overwrite locale
SELECT
  public.upsert_my_profile('you', ARRAY['el', 'en'], NULL, NULL, 'Εξάρχεια');
SELECT
  is((
      SELECT
        locale
      FROM
        public.get_my_profile()),
      'el',
      'legacy upsert preserves locale');
SELECT
  throws_ok($$ SELECT public.set_my_locale('EL-GR!'); $$, '22023', 'invalid_locale', 'invalid locale format is rejected');
SELECT
  set_config('request.jwt.claims', '', TRUE);
SELECT
  throws_ok($$ SELECT public.set_my_locale('el'); $$, '28000', 'not_authenticated', 'unauthenticated set_my_locale is rejected');
SELECT
  *
FROM
  finish();
ROLLBACK;
