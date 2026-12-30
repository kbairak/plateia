BEGIN;
CREATE EXTENSION IF NOT EXISTS pgtap WITH SCHEMA extensions;
SET local search_path = extensions, public;
SELECT
  plan(8);
SELECT
  set_config('request.jwt.claims', '{"sub":"22222222-2222-2222-2222-222222222222"}', TRUE);
SELECT
  ok(has_function_privilege('authenticated', 'public.delete_my_account()', 'EXECUTE'),
    'authenticated can execute delete_my_account');
SELECT
  is(has_function_privilege('anon', 'public.delete_my_account()', 'EXECUTE'),
    FALSE,
    'anon cannot execute delete_my_account');
SELECT
  public.create_post('delete me', 300, FALSE, 'en', TRUE, NULL, NULL, NULL);
SELECT
  public.save_push_subscription('https://push.test/delete-account', 'p256dh-d', 'auth-d', 'web');
SELECT
  lives_ok($$ SELECT public.delete_my_account(); $$, 'delete_my_account succeeds');
SELECT
  is((
      SELECT
        count(*)::int
      FROM
        auth.users
      WHERE
        id = '22222222-2222-2222-2222-222222222222'), 0, 'auth user removed');
SELECT
  is((
      SELECT
        count(*)::int
      FROM
        public.profiles
      WHERE
        id = '22222222-2222-2222-2222-222222222222'), 0, 'profile removed');
SELECT
  is((
      SELECT
        count(*)::int
      FROM
        public.posts
      WHERE
        author_id = '22222222-2222-2222-2222-222222222222'), 0, 'posts removed');
SELECT
  is((
      SELECT
        count(*)::int
      FROM
        public.push_subscriptions
      WHERE
        user_id = '22222222-2222-2222-2222-222222222222'), 0, 'push subscriptions removed');
SELECT
  set_config('request.jwt.claims', '', TRUE);
SELECT
  throws_ok($$ SELECT public.delete_my_account(); $$, '28000', 'not_authenticated', 'unauthenticated call is rejected');
SELECT
  *
FROM
  finish();
ROLLBACK;
