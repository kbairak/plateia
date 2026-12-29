BEGIN;
CREATE EXTENSION IF NOT EXISTS pgtap WITH SCHEMA extensions;
SET local search_path = extensions, public;
SELECT
  plan(4);
SELECT
  set_config('request.jwt.claims', '{"sub":"22222222-2222-2222-2222-222222222222"}', TRUE);
SELECT
  lives_ok($$ SELECT public.create_post('14 day note', 1209600, FALSE, 'en', TRUE, NULL, NULL, NULL); $$, 'create_post accepts 14d');
SELECT
  lives_ok($$ SELECT public.create_post('30 day note', 2592000, FALSE, 'en', TRUE, NULL, NULL, NULL); $$, 'create_post accepts 30d');
SELECT
  throws_ok($$ SELECT public.create_post('bad ttl', 12345, FALSE, 'en', TRUE, NULL, NULL, NULL); $$, '22023', 'invalid_ttl', 'create_post rejects non-preset TTL');
SELECT
  is((
      SELECT
        count(*)::int
      FROM
        public.posts
      WHERE
        author_id = '22222222-2222-2222-2222-222222222222'
        AND text IN ('14 day note', '30 day note')),
      2,
      'both long presets were inserted');
SELECT
  *
FROM
  finish();
ROLLBACK;
