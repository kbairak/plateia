BEGIN;
CREATE EXTENSION IF NOT EXISTS pgtap WITH SCHEMA extensions;
SET local search_path = extensions, public;
SELECT
  plan(4);
SELECT
  set_config('request.jwt.claims', '{"sub":"22222222-2222-2222-2222-222222222222"}', TRUE);
CREATE temp TABLE target AS
SELECT
  p.id
FROM
  public.posts p
WHERE
  p.author_id = '11111111-1111-1111-1111-111111111111'
  AND p.status = 'open'
  AND p.expires_at > now()
LIMIT 1;
SELECT
  lives_ok(format('select public.swipe_post(%L, %L)',(
        SELECT
          id
        FROM target), 'skipped'), 'skip swipe succeeds');
SELECT
  is((
      SELECT
        count(*)::int
      FROM
        public.swipes
      WHERE
        user_id = '22222222-2222-2222-2222-222222222222'
        AND post_id =(
          SELECT
            id
          FROM
            target)),
        1,
        'skip is recorded');
SELECT
  lives_ok(format('select public.undo_swipe(%L)',(
        SELECT
          id
        FROM target)), 'undo succeeds');
SELECT
  is((
      SELECT
        count(*)::int
      FROM
        public.swipes
      WHERE
        user_id = '22222222-2222-2222-2222-222222222222'
        AND post_id =(
          SELECT
            id
          FROM
            target)),
        0,
        'undo removes the swipe so the post can resurface');
SELECT
  *
FROM
  finish();
ROLLBACK;
