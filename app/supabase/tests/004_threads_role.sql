BEGIN;
CREATE EXTENSION IF NOT EXISTS pgtap WITH SCHEMA extensions;
SET local search_path = extensions, public;
SELECT
  plan(9);
-- Viewer swipes interested and starts a chat on the author's post.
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
        FROM target), 'interested'), 'viewer swipes interested');
SELECT
  is(public.count_my_interested(),
    1,
    'shortlist badge counts an unacted swipe');
-- The shortlist indicates whether a thread already exists for the post.
SELECT
  is((
      SELECT
        thread_id
      FROM
        public.get_interested()
      WHERE
        post_id =(
          SELECT
            id
          FROM
            target)),
        NULL,
        'the shortlist shows no thread before one starts');
SELECT
  lives_ok(format('select public.start_chat(%L)',(
        SELECT
          id
        FROM target)), 'viewer starts chat');
SELECT
  is(public.count_my_interested(),
    0,
    'starting a chat clears the shortlist badge');
SELECT
  is((
      SELECT
        thread_id
      FROM
        public.get_interested()
      WHERE
        post_id =(
          SELECT
            id
          FROM
            target)) IS NOT NULL,
        TRUE,
        'the shortlist exposes the thread once it exists');
-- Starting a chat alone must not surface the thread to either party.
SELECT
  is((
      SELECT
        count(*)::int
      FROM
        public.get_my_threads()
      WHERE
        post_id =(
          SELECT
            id
          FROM
            target)),
        0,
        'a thread with no messages is not listed');
-- The first message is what starts the conversation.
INSERT INTO public.messages(thread_id, sender_id, body)
SELECT
  t.id,
  '22222222-2222-2222-2222-222222222222',
  'γεια'
FROM
  public.threads t
WHERE
  t.post_id =(
    SELECT
      id
    FROM
      target);
SELECT
  is((
      SELECT
        my_role
      FROM
        public.get_my_threads()
      WHERE
        post_id =(
          SELECT
            id
          FROM
            target)),
        'responder',
        'viewer sees the thread as responder');
-- The post owner sees the same thread as author.
SELECT
  set_config('request.jwt.claims', '{"sub":"11111111-1111-1111-1111-111111111111"}', TRUE);
SELECT
  is((
      SELECT
        my_role
      FROM
        public.get_my_threads()
      WHERE
        post_id =(
          SELECT
            id
          FROM
            target)),
        'author',
        'post owner sees the thread as author');
SELECT
  *
FROM
  finish();
ROLLBACK;
