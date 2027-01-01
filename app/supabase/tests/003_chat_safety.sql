BEGIN;
CREATE EXTENSION IF NOT EXISTS pgtap WITH SCHEMA extensions;
SET local search_path = extensions, public;
SELECT
  plan(8);
SELECT
  set_config('request.jwt.claims', '{"sub":"22222222-2222-2222-2222-222222222222"}', TRUE);
CREATE temp TABLE target AS
SELECT
  p.id
FROM
  public.posts p
WHERE
  p.author_id = '11111111-1111-1111-1111-111111111111'
  AND p.is_remote = FALSE
  AND p.nsfw = FALSE
  AND p.status = 'open'
  AND p.expires_at > now()
LIMIT 1;
SELECT
  lives_ok(format('select public.swipe_post(%L, %L)',(
        SELECT
          id
        FROM target), 'interested'), 'interested swipe succeeds');
SELECT
  is((
      SELECT
        interested_count
      FROM
        public.posts
      WHERE
        id =(
          SELECT
            id
          FROM
            target)),
        1,
        'interested_count increments once');
SELECT
  lives_ok(format('select public.swipe_post(%L, %L)',(
        SELECT
          id
        FROM target), 'interested'), 'duplicate interested swipe is idempotent');
SELECT
  is((
      SELECT
        interested_count
      FROM
        public.posts
      WHERE
        id =(
          SELECT
            id
          FROM
            target)),
        1,
        'duplicate interested swipe does not double count');
SELECT
  lives_ok(format('select public.start_chat(%L)',(
        SELECT
          id
        FROM target)), 'start_chat succeeds when interested');
SELECT
  is((
      SELECT
        count(*)::int
      FROM
        public.threads
      WHERE
        post_id =(
          SELECT
            id
          FROM
            target)),
        1,
        'exactly one thread created');
SELECT
  lives_ok(format('select public.start_chat(%L)',(
        SELECT
          id
        FROM target)), 'start_chat is idempotent');
SELECT
  is((
      SELECT
        count(*)::int
      FROM
        public.threads
      WHERE
        post_id =(
          SELECT
            id
          FROM
            target)),
        1,
        'repeat start_chat does not create a second thread');
SELECT
  *
FROM
  finish();
ROLLBACK;
