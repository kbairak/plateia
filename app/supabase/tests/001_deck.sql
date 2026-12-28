BEGIN;
CREATE EXTENSION IF NOT EXISTS pgtap WITH SCHEMA extensions;
SET local search_path = extensions, public;
SELECT
  plan(7);
-- act as the seeded viewer
SELECT
  set_config('request.jwt.claims', '{"sub":"22222222-2222-2222-2222-222222222222"}', TRUE);
SELECT
  ok((
      SELECT
        count(*)
      FROM
        public.get_deck('near', 'recent', 25, FALSE, NULL)) >= 3,
      'near deck returns local open posts');
SELECT
  ok((
      SELECT
        bool_and(NOT is_remote)
      FROM
        public.get_deck('near', 'recent', 25, FALSE, NULL)),
      'near deck excludes remote posts');
SELECT
  ok((
      SELECT
        bool_and(NOT nsfw)
      FROM
        public.get_deck('near', 'recent', 25, FALSE, NULL)),
      'near deck hides NSFW by default');
SELECT
  ok((
      SELECT
        bool_and(expires_at > now())
      FROM
        public.get_deck('near', 'recent', 25, FALSE, NULL)),
      'near deck excludes expired posts');
SELECT
  ok((
      SELECT
        count(*)
      FROM
        public.get_deck('near', 'recent', 25, TRUE, NULL)) >(
        SELECT
          count(*)
        FROM
          public.get_deck('near', 'recent', 25, FALSE, NULL)),
        'the Show NSFW toggle surfaces the NSFW post');
SELECT
  ok((
      SELECT
        bool_and(is_remote)
      FROM
        public.get_deck('remote', 'recent', 25, FALSE, NULL)),
      'remote deck returns only remote posts');
SELECT
  is((
      SELECT
        count(*)::int
      FROM
        public.get_deck('near', 'recent', 100, FALSE, ARRAY['de'])),
      1,
      'language filter restricts the deck to the selected language');
SELECT
  *
FROM
  finish();
ROLLBACK;
