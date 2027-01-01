BEGIN;
CREATE EXTENSION IF NOT EXISTS pgtap WITH SCHEMA extensions;
SET local search_path = extensions, public;
SELECT
  plan(10);
SELECT
  is(has_function_privilege('anon', 'public.set_post_nsfw(uuid,boolean)', 'EXECUTE'),
    FALSE,
    'anon cannot execute set_post_nsfw');
SELECT
  is(has_function_privilege('authenticated', 'public.set_post_nsfw(uuid,boolean)', 'EXECUTE'),
    TRUE,
    'authenticated can execute set_post_nsfw');
SELECT
  set_config('request.jwt.claims', '', TRUE);
SELECT
  throws_ok($$ SELECT public.set_post_nsfw(gen_random_uuid(), TRUE); $$, '28000', 'not_authenticated', 'unauthenticated set_post_nsfw rejected');
SELECT
  set_config('request.jwt.claims', '{"sub":"22222222-2222-2222-2222-222222222222"}', TRUE);
CREATE temp TABLE own_post AS
SELECT
  public.create_post('viewer nsfw toggle target', 3600, FALSE, 'en', TRUE, NULL, NULL, NULL) AS id;
CREATE temp TABLE author_post AS
SELECT
  id
FROM
  public.posts
WHERE
  author_id = '11111111-1111-1111-1111-111111111111'
LIMIT 1;
SELECT
  throws_ok($$ SELECT public.set_post_nsfw((SELECT id FROM own_post), NULL); $$, '22023', 'invalid_nsfw', 'null nsfw rejected');
SELECT
  throws_ok(format('SELECT public.set_post_nsfw(%L, TRUE)',(
        SELECT
          id
        FROM author_post)), 'P0001', 'not_editable', 'non-author cannot change post nsfw');
SELECT
  throws_ok($$ SELECT public.set_post_nsfw('99999999-9999-4999-8999-999999999999'::uuid, TRUE); $$, 'P0001', 'not_editable', 'missing post cannot change nsfw');
SELECT
  lives_ok(format('SELECT public.set_post_nsfw(%L, TRUE)',(
        SELECT
          id
        FROM own_post)), 'author can mark own post NSFW');
SELECT
  is((
      SELECT
        nsfw
      FROM
        public.posts
      WHERE
        id =(
          SELECT
            id
          FROM
            own_post)),
        TRUE,
        'nsfw flag updated to true');
SELECT
  lives_ok(format('SELECT public.set_post_nsfw(%L, FALSE)',(
        SELECT
          id
        FROM own_post)), 'author can unmark own post NSFW');
SELECT
  is((
      SELECT
        nsfw
      FROM
        public.posts
      WHERE
        id =(
          SELECT
            id
          FROM
            own_post)),
        FALSE,
        'nsfw flag updated to false');
SELECT
  *
FROM
  finish();
ROLLBACK;
