BEGIN;
CREATE EXTENSION IF NOT EXISTS pgtap WITH SCHEMA extensions;
SET local search_path = extensions, public;
SELECT
  plan(13);
INSERT INTO auth.users(id, instance_id, aud, role, email, created_at, updated_at)
  VALUES ('33333333-3333-3333-3333-333333333333', '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 'b@example.com', now(), now());
INSERT INTO public.profiles(id, handle, languages)
  VALUES ('33333333-3333-3333-3333-333333333333', 'babs', ARRAY['en']);
CREATE temp TABLE posts AS
SELECT
  p.id,
  row_number() OVER (ORDER BY p.id) AS rn
FROM
  public.posts p
WHERE
  p.author_id = '11111111-1111-1111-1111-111111111111'
  AND p.status = 'open'
  AND p.expires_at > now()
LIMIT 2;
-- Viewer starts direct chats with the author on two different posts.
SELECT
  set_config('request.jwt.claims', '{"sub":"22222222-2222-2222-2222-222222222222"}', TRUE);
SELECT
  public.swipe_post((
    SELECT
      id
    FROM posts
    WHERE
      rn = 1), 'interested');
CREATE temp TABLE direct1 AS
SELECT
  public.start_chat((
    SELECT
      id
    FROM posts
    WHERE
      rn = 1)) AS id;
INSERT INTO public.messages(thread_id, sender_id, body)
  VALUES ((
      SELECT
        id
      FROM
        direct1),
      '22222222-2222-2222-2222-222222222222',
      'first post');
SELECT
  public.swipe_post((
    SELECT
      id
    FROM posts
    WHERE
      rn = 2), 'interested');
CREATE temp TABLE direct2 AS
SELECT
  public.start_chat((
    SELECT
      id
    FROM posts
    WHERE
      rn = 2)) AS id;
INSERT INTO public.messages(thread_id, sender_id, body)
  VALUES ((
      SELECT
        id
      FROM
        direct2),
      '22222222-2222-2222-2222-222222222222',
      'second post');
-- Before the author replies, the direct peer id is hidden like the handle.
SELECT
  is((
      SELECT
        other_user_id
      FROM
        public.get_my_threads(2, NULL, NULL,(
            SELECT
              id
            FROM posts
            WHERE
              rn = 1))),
      NULL::uuid,
      'other_user_id stays hidden until the peer replies');
-- Author replies on post 1; viewer now sees the author id.
SELECT
  set_config('request.jwt.claims', '{"sub":"11111111-1111-1111-1111-111111111111"}', TRUE);
INSERT INTO public.messages(thread_id, sender_id, body)
  VALUES ((
      SELECT
        id
      FROM
        direct1),
      '11111111-1111-1111-1111-111111111111',
      'reply on first');
SELECT
  set_config('request.jwt.claims', '{"sub":"22222222-2222-2222-2222-222222222222"}', TRUE);
SELECT
  is((
      SELECT
        other_user_id
      FROM
        public.get_my_threads(2, NULL, NULL,(
            SELECT
              id
            FROM posts
            WHERE
              rn = 1))),
      '11111111-1111-1111-1111-111111111111'::uuid,
      'other_user_id is revealed after the peer replies');
SELECT
  is((
      SELECT
        other_user_id
      FROM
        public.get_thread((
          SELECT
            id
          FROM direct1))),
      '11111111-1111-1111-1111-111111111111'::uuid,
      'get_thread exposes the revealed peer id');
-- Only the post author can ensure and manage a post's group chat.
SELECT
  throws_ok(format('select public.ensure_post_group(%L)',(
        SELECT
          id
        FROM posts
        WHERE
          rn = 1)), '42501', 'forbidden', 'non-author cannot open the group chat');
SELECT
  set_config('request.jwt.claims', '{"sub":"11111111-1111-1111-1111-111111111111"}', TRUE);
CREATE temp TABLE grp AS
SELECT
  public.ensure_post_group((
    SELECT
      id
    FROM posts
    WHERE
      rn = 1)) AS id;
SELECT
  ok((
      SELECT
        t.kind = 'group'
        AND tp.role = 'owner'
      FROM
        public.threads t
        JOIN public.thread_participants tp ON tp.thread_id = t.id
      WHERE
        t.id =(
          SELECT
            id
          FROM
            grp)
          AND tp.user_id = '11111111-1111-1111-1111-111111111111'),
        'ensure creates a group owned by the post author');
SELECT
  is(public.ensure_post_group((
      SELECT
        id
      FROM posts
      WHERE
        rn = 1)),
(
      SELECT
        id
      FROM
        grp),
      'ensure is idempotent');
SELECT
  is(public.sync_post_group_members((
      SELECT
        id
      FROM posts
      WHERE
        rn = 1), ARRAY['22222222-2222-2222-2222-222222222222']::uuid[]),(
      SELECT
        id
      FROM
        grp),
      'adding members reuses the ensured group');
INSERT INTO public.messages(thread_id, sender_id, body)
  VALUES ((
      SELECT
        id
      FROM
        grp),
      '22222222-2222-2222-2222-222222222222',
      'group hello');
-- Author filters: one post returns its direct and group threads.
SELECT
  is((
      SELECT
        count(*)::int
      FROM
        public.get_my_threads(30, NULL, NULL,(
            SELECT
              id
            FROM posts
            WHERE
              rn = 1))),
      2,
      'post filter returns direct and group chats for that post');
SELECT
  ok((
      SELECT
        bool_and(thread_id =(
            SELECT
              id
            FROM grp)
          OR thread_id =(
            SELECT
              id
            FROM direct1))
      FROM
        public.get_my_threads(30, NULL, NULL,(
            SELECT
              id
            FROM posts
          WHERE
            rn = 1))),
      'post filter excludes other posts');
SELECT
  is((
      SELECT
        count(*)::int
      FROM
        public.get_my_threads(30, NULL, NULL,(
            SELECT
              id
            FROM posts
            WHERE
              rn = 2))),
      1,
      'second post filter returns only its direct chat');
-- User filter returns every shared pairing, including the shared group.
SELECT
  is((
      SELECT
        count(*)::int
      FROM
        public.get_my_threads(30, NULL, NULL, NULL, '22222222-2222-2222-2222-222222222222'::uuid)),
      3,
      'user filter returns direct chats and shared groups with that user');
SELECT
  is((
      SELECT
        count(*)::int
      FROM
        public.get_my_threads(30, NULL, NULL, NULL, '33333333-3333-3333-3333-333333333333'::uuid)),
      0,
      'user filter excludes people with no shared chat');
SELECT
  is((
      SELECT
        count(*)::int
      FROM
        public.get_my_threads(30, NULL, NULL,(
            SELECT
              id
            FROM posts
            WHERE
              rn = 1), '33333333-3333-3333-3333-333333333333'::uuid)),
      0,
      'post and user filters combine');
SELECT
  *
FROM
  finish();
ROLLBACK;
