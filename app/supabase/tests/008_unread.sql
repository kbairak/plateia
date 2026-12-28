BEGIN;
CREATE EXTENSION IF NOT EXISTS pgtap WITH SCHEMA extensions;
SET local search_path = extensions, public;
SELECT
  plan(6);
-- Viewer shortlists and starts a chat on the author's post.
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
  public.swipe_post((
    SELECT
      id
    FROM target), 'interested');
CREATE temp TABLE t AS
SELECT
  public.start_chat((
    SELECT
      id
    FROM target)) AS id;
-- The viewer sends the first message.
INSERT INTO public.messages(thread_id, sender_id, body)
  VALUES ((
      SELECT
        id
      FROM
        t),
      '22222222-2222-2222-2222-222222222222',
      'γεια');
-- My own message is never unread to me.
SELECT
  is((
      SELECT
        unread
      FROM
        public.get_my_threads()
      WHERE
        post_id =(
          SELECT
            id
          FROM
            target)),
        FALSE,
        'own message is not unread to the sender');
SELECT
  is(public.count_unread_threads(),
    0,
    'no unread threads for the sender');
-- The author has not opened it: unread, and it counts toward the badge.
SELECT
  set_config('request.jwt.claims', '{"sub":"11111111-1111-1111-1111-111111111111"}', TRUE);
SELECT
  is((
      SELECT
        unread
      FROM
        public.get_my_threads()
      WHERE
        post_id =(
          SELECT
            id
          FROM
            target)),
        TRUE,
        'an unread message marks the thread unread');
SELECT
  is(public.count_unread_threads(),
    1,
    'the unread thread is counted');
-- Opening it clears the flag.
SELECT
  public.mark_thread_read((
    SELECT
      id
    FROM t));
SELECT
  is((
      SELECT
        unread
      FROM
        public.get_my_threads()
      WHERE
        post_id =(
          SELECT
            id
          FROM
            target)),
        FALSE,
        'marking read clears unread');
SELECT
  is(public.count_unread_threads(),
    0,
    'the badge count drops to zero');
SELECT
  *
FROM
  finish();
ROLLBACK;
