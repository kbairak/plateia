BEGIN;
CREATE EXTENSION IF NOT EXISTS pgtap WITH SCHEMA extensions;
SET local search_path = extensions, public;
SELECT
  plan(6);
-- Browsing surfaces never transmit an author handle ---------------------------
SELECT
  ok(position('author_handle' IN pg_get_function_result('public.get_deck(text,text,integer,boolean,text[],integer,text)'::regprocedure)) = 0,
    'get_deck transmits no author_handle');
SELECT
  ok(position('author_handle' IN pg_get_function_result('public.get_interested(integer,text)'::regprocedure)) = 0,
    'get_interested transmits no author_handle');
-- Set up a thread: the viewer shortlists and starts a chat on the author's post.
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
-- Before the author replies, the handle is hidden on both chat surfaces -------
SELECT
  is((
      SELECT
        other_handle
      FROM
        public.get_thread((
          SELECT
            id
          FROM t))),
      NULL,
      'get_thread hides the handle until the other participant replies');
SELECT
  is((
      SELECT
        other_handle
      FROM
        public.get_my_threads()
      WHERE
        post_id =(
          SELECT
            id
          FROM
            target)),
        NULL,
        'get_my_threads hides the handle until the other participant replies');
-- The author replies; the handle is now revealed to the viewer ----------------
INSERT INTO public.messages(thread_id, sender_id, body)
  VALUES ((
      SELECT
        id
      FROM
        t),
      '11111111-1111-1111-1111-111111111111',
      'γεια σου');
SELECT
  is((
      SELECT
        other_handle
      FROM
        public.get_thread((
          SELECT
            id
          FROM t))),
      'martha',
      'get_thread reveals the handle after the other participant replies');
SELECT
  is((
      SELECT
        other_handle
      FROM
        public.get_my_threads()
      WHERE
        post_id =(
          SELECT
            id
          FROM
            target)),
        'martha',
        'get_my_threads reveals the handle after the other participant replies');
SELECT
  *
FROM
  finish();
ROLLBACK;
