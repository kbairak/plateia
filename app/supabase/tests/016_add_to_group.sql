BEGIN;
CREATE EXTENSION IF NOT EXISTS pgtap WITH SCHEMA extensions;
SET local search_path = extensions, public;
SELECT
  plan(11);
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
  public.swipe_post((
    SELECT
      id
    FROM target), 'interested');
CREATE temp TABLE direct AS
SELECT
  public.start_chat((
    SELECT
      id
    FROM target)) AS id;
INSERT INTO public.messages(thread_id, sender_id, body)
  VALUES ((
      SELECT
        id
      FROM
        direct),
      '22222222-2222-2222-2222-222222222222',
      'hello author');
-- Author is offered the action; the responder is not.
SELECT
  set_config('request.jwt.claims', '{"sub":"11111111-1111-1111-1111-111111111111"}', TRUE);
SELECT
  ok((
      SELECT
        can_add_to_group
      FROM
        public.get_thread((
          SELECT
            id
          FROM direct))),
      'post author sees can_add_to_group for a direct peer');
SELECT
  set_config('request.jwt.claims', '{"sub":"22222222-2222-2222-2222-222222222222"}', TRUE);
SELECT
  ok(NOT (
      SELECT
        can_add_to_group
      FROM
        public.get_thread((
          SELECT
            id
          FROM direct))),
      'non-author does not see can_add_to_group');
SELECT
  throws_ok(format('select public.add_peer_to_post_group(%L)',(
        SELECT
          id
        FROM direct)), '42501', 'forbidden', 'non-author cannot add peer to group');
-- Author adds the peer in one call; group is created lazily.
SELECT
  set_config('request.jwt.claims', '{"sub":"11111111-1111-1111-1111-111111111111"}', TRUE);
CREATE temp TABLE grp AS
SELECT
  public.add_peer_to_post_group((
    SELECT
      id
    FROM direct)) AS id;
SELECT
  ok((
      SELECT
        t.kind = 'group'
        AND t.post_id =(
          SELECT
            id
          FROM
            target)
        FROM
          public.threads t
        WHERE
          t.id =(
            SELECT
              id
            FROM
              grp)),
          'adding creates the post group chat');
SELECT
  is((
      SELECT
        count(*)::int
      FROM
        public.thread_participants
      WHERE
        thread_id =(
          SELECT
            id
          FROM
            grp)),
        2,
        'group contains author and added peer');
SELECT
  ok(NOT (
      SELECT
        can_add_to_group
      FROM
        public.get_thread((
          SELECT
            id
          FROM direct))),
      'button hides after peer is added');
SELECT
  is((
      SELECT
        count(*)::int
      FROM
        public.get_my_threads(30, NULL, NULL, NULL, NULL)
      WHERE
        thread_id =(
          SELECT
            id
          FROM
            grp)),
        1,
        'group appears in the author chat list before messages');
SELECT
  set_config('request.jwt.claims', '{"sub":"22222222-2222-2222-2222-222222222222"}', TRUE);
SELECT
  is((
      SELECT
        count(*)::int
      FROM
        public.get_my_threads(30, NULL, NULL, NULL, NULL)
      WHERE
        thread_id =(
          SELECT
            id
          FROM
            grp)),
        1,
        'group appears in the added peer chat list before messages');
SELECT
  set_config('request.jwt.claims', '{"sub":"11111111-1111-1111-1111-111111111111"}', TRUE);
SELECT
  is(public.add_peer_to_post_group((
      SELECT
        id
      FROM direct)),
(
      SELECT
        id
      FROM
        grp),
      'adding the same peer again reuses the group');
SELECT
  is((
      SELECT
        count(*)::int
      FROM
        public.thread_participants
      WHERE
        thread_id =(
          SELECT
            id
          FROM
            grp)),
        2,
        'repeat add does not duplicate membership');
SELECT
  is(public.ensure_post_group((
      SELECT
        id
      FROM target)),
(
      SELECT
        id
      FROM
        grp),
      'group screen opens the same group thread');
SELECT
  *
FROM
  finish();
ROLLBACK;
